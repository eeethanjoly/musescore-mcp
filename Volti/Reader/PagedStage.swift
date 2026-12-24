import PencilKit
import UIKit

/// Tout ce que la scène doit savoir pour s'afficher.
struct StageState: Equatable {
    var displays: [PageDisplay]
    var flow: PageFlow
    var position: ReadingPosition
    var paper: Paper
    var animate: Bool
    var pencilWrites: Bool
    var tapZone: Double
    var tool: SavedTool

    func content(at p: ReadingPosition) -> SpreadContent? {
        let indices = flow.visiblePages(at: p).filter(displays.indices.contains)
        guard let first = indices.first else { return nil }
        let halved = flow.mode == .half && flow.normalized(p).half && indices.count == 2
        return SpreadContent(displays: indices.map { displays[$0] }, split: halved ? (displays[first].page.split ?? 0.5) : nil)
    }
}

/// Ce que la scène demande au lecteur.
@MainActor
protocol StageDelegate: AnyObject {
    /// Avance ou recule. Renvoie `false` si l'on est au bout.
    @discardableResult func turn(_ direction: Int) -> Bool
    func toggleChrome()
    func openLink(_ id: UUID)
    func viewportChanged(_ size: CGSize)
    func keyPressed(_ code: Int) -> Bool
    func pencilDoubleTapped()
    func annotate(pageAt index: Int)
}

@MainActor
protocol Stage: AnyObject {
    func apply(_ state: StageState, direction: Int)
    func flush()
}

/// Les modes à pages : une page, deux pages, demi-page.
///
/// En avançant, c'est la page lue qui s'en va, et la suivante est déjà en place dessous, immobile :
/// on peut lire sa première mesure dès le début du geste.
final class PagedStage: UIViewController, Stage, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    weak var delegate: StageDelegate?

    private let images: PageImages
    private let desk: InkDesk
    private var state: StageState?
    private var current: SpreadView?
    private var leaving: [SpreadView] = []
    private var drag: (view: SpreadView, other: SpreadView, direction: Int)?
    private var release: (offset: CGFloat, velocity: CGFloat)?
    private var prefetching: Task<Void, Never>?
    private var isZoomed = false
    private let pan = UIPanGestureRecognizer()

    init(images: PageImages, desk: InkDesk) {
        self.images = images
        self.desk = desk
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.clipsToBounds = true
        view.accessibilityIdentifier = "scene"
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.allowedTouchTypes = fingers
        tap.delegate = self
        view.addGestureRecognizer(tap)
        pan.addTarget(self, action: #selector(panned))
        pan.allowedTouchTypes = fingers
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        view.addInteraction(pencil)
    }

    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        current?.frame = view.bounds
        delegate?.viewportChanged(view.bounds.size)
    }

    // MARK: Affichage

    func apply(_ new: StageState, direction: Int) {
        let old = state
        guard new != old else { return }
        state = new
        view.backgroundColor = new.paper.color
        guard let content = new.content(at: new.position) else {
            current?.removeFromSuperview()
            current = nil
            return
        }
        let moved = old.map { $0.position != new.position || $0.flow != new.flow } ?? true
        guard let current, moved, direction != 0 else {
            finishTurns()
            show(content, in: self.current ?? insertSpread())
            settle()
            return
        }
        guard new.animate, !UIAccessibility.isReduceMotionEnabled, view.window != nil, view.bounds.width > 1 else {
            finishTurns()
            show(content, in: current)
            settle()
            return
        }
        animateTurn(from: current, to: content, direction: direction, old: old, new: new)
    }

    private func insertSpread(below other: SpreadView? = nil) -> SpreadView {
        let v = SpreadView(images: images, desk: desk)
        v.frame = view.bounds
        v.onLink = { [weak self] in self?.delegate?.openLink($0) }
        v.onZoom = { [weak self] in self?.isZoomed = $0 }
        if let state { v.tool = PencilTools.tool(state.tool) }
        if let other { view.insertSubview(v, belowSubview: other) } else { view.addSubview(v) }
        if current == nil { current = v }
        return v
    }

    private func show(_ content: SpreadContent, in v: SpreadView) {
        if let state { v.tool = PencilTools.tool(state.tool) }
        v.show(content)
    }

    private func animateTurn(from old: SpreadView, to content: SpreadContent, direction: Int, old before: StageState?, new: StageState) {
        // La page suivante déjà découverte par le doigt sert telle quelle : pas de clignotement au lâcher.
        let held = drag.flatMap { $0.direction == direction && $0.view === old ? $0.other : nil }
        if held != nil { drag = nil }
        finishTurns()
        old.flush()
        isZoomed = false
        let wasHalf = before.map { $0.flow.normalized($0.position).half } ?? false
        let isHalf = new.flow.normalized(new.position).half
        let split = CGFloat((wasHalf ? before?.content(at: before!.position)?.split : content.split) ?? 0.5)

        if new.flow.mode == .half, before?.flow.mode == .half, wasHalf != isHalf {
            // Le rideau : la page suivante descend du haut, en deux temps.
            let incoming = direction > 0 ? insertSpread() : insertSpread(below: old)
            show(content, in: incoming)
            current = incoming
            leaving = [old]
            if direction > 0 {
                incoming.reveal(from: wasHalf ? split : 0, to: isHalf ? split : 1, duration: 0.24) { [weak self] in self?.finish(old) }
            } else {
                old.reveal(from: split, to: 0, duration: 0.2) { [weak self] in self?.finish(old) }
            }
            return
        }

        let width = view.bounds.width
        let start = release
        release = nil
        let forward = direction > 0
        let incoming: SpreadView
        incoming = held ?? (forward ? insertSpread(below: old) : insertSpread())
        show(content, in: incoming)
        current = incoming
        leaving = [old]
        let moving = forward ? old : incoming
        let from = start?.offset ?? (forward ? 0 : -width)
        let target = forward ? -width : 0
        moving.transform = CGAffineTransform(translationX: from, y: 0)
        addShadow(to: moving)
        let distance = max(abs(target - from), 1)
        let speed = abs(start?.velocity ?? 0) / distance
        UIView.animate(withDuration: start == nil ? 0.26 : 0.32, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: min(speed, 12),
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            moving.transform = CGAffineTransform(translationX: target, y: 0)
        } completion: { [weak self] _ in
            moving.layer.shadowOpacity = 0
            self?.finish(old)
        }
    }

    private func addShadow(to v: UIView) {
        v.layer.masksToBounds = false
        v.layer.shadowColor = UIColor.black.cgColor
        v.layer.shadowOpacity = 0.16
        v.layer.shadowRadius = 12
        v.layer.shadowOffset = .zero
        v.layer.shadowPath = CGPath(rect: v.bounds, transform: nil)
    }

    private func finish(_ v: SpreadView) {
        guard leaving.contains(where: { $0 === v }) else { return }
        leaving.removeAll { $0 === v }
        v.flush()
        v.removeFromSuperview()
        if leaving.isEmpty { settle() }
    }

    /// Un nouveau coup de pédale pendant une animation : on la termine d'un coup, sans perdre de tourne.
    private func finishTurns() {
        if let drag { drag.other.removeFromSuperview(); self.drag = nil }
        for v in leaving {
            v.layer.removeAllAnimations()
            v.flush()
            v.removeFromSuperview()
        }
        leaving.removeAll()
        if let current {
            current.layer.removeAllAnimations()
            current.layer.mask = nil
            current.transform = .identity
            current.frame = view.bounds
        }
    }

    /// Page immobile : on pose le stylet et on prépare les voisines.
    private func settle() {
        guard let state, let current, leaving.isEmpty, drag == nil else { return }
        if state.pencilWrites { current.attachCanvases() }
        let p = state.position
        let around = [state.flow.next(after: p), state.flow.next(after: p).flatMap(state.flow.next), state.flow.previous(before: p)]
        let area = view.bounds.size
        let scale = traitCollection.displayScale
        prefetching?.cancel()
        prefetching = Task { [images, desk] in
            for p in around.compactMap({ $0 }) {
                guard let content = state.content(at: p) else { continue }
                let slot = content.displays.count == 2 && content.split == nil ? CGSize(width: area.width / 2, height: area.height) : area
                for display in content.displays {
                    if Task.isCancelled { return }
                    await PageView.prefetch(display, area: slot, scale: scale, images: images, desk: desk)
                }
            }
        }
    }

    func flush() { current?.flush() }

    // MARK: Doigts

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard let state, let current else { return }
        let p = g.location(in: view)
        let x = p.x / max(view.bounds.width, 1)
        if isZoomed { delegate?.toggleChrome(); return }
        if current.hasLink(at: view.convert(p, to: current)) { return }
        if x < state.tapZone { if delegate?.turn(-1) == false { bump(1) } }
        else if x > 1 - state.tapZone { if delegate?.turn(1) == false { bump(-1) } }
        else { delegate?.toggleChrome() }
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard let state, let current else { return }
        let x = g.translation(in: view).x
        let width = view.bounds.width
        let interactive = state.flow.mode != .half && state.animate && !UIAccessibility.isReduceMotionEnabled
        switch g.state {
        case .changed:
            guard interactive else { return }
            if drag == nil, abs(x) > 4 {
                finishTurns()
                let direction = x < 0 ? 1 : -1
                let p = direction > 0 ? state.flow.next(after: state.position) : state.flow.previous(before: state.position)
                guard let p, let content = state.content(at: p) else {
                    current.transform = CGAffineTransform(translationX: x * 0.25, y: 0) // au bout : ça résiste
                    return
                }
                current.flush()
                let other = direction > 0 ? insertSpread(below: current) : insertSpread()
                show(content, in: other)
                addShadow(to: direction > 0 ? current : other)
                drag = (current, other, direction)
            }
            guard let drag else { current.transform = CGAffineTransform(translationX: x * 0.25, y: 0); return }
            if drag.direction > 0 { drag.view.transform = CGAffineTransform(translationX: min(0, x), y: 0) }
            else { drag.other.transform = CGAffineTransform(translationX: min(0, -width + max(0, x)), y: 0) }
        case .ended, .cancelled:
            let velocity = g.velocity(in: view).x
            let projected = x + velocity * 0.12
            let go = g.state == .ended && abs(projected) > width * 0.25
            guard let drag else {
                let direction = projected < 0 ? 1 : -1
                if !interactive, go, delegate?.turn(direction) == true { return }
                springBack(current)
                return
            }
            let agrees = drag.direction > 0 ? projected < 0 : projected > 0
            if go && agrees {
                release = (drag.direction > 0 ? min(0, x) : min(0, -width + max(0, x)), velocity)
                if delegate?.turn(drag.direction) == true { return }
                release = nil
            }
            cancel(drag, velocity: velocity)
        default: break
        }
    }

    private func cancel(_ d: (view: SpreadView, other: SpreadView, direction: Int), velocity: CGFloat) {
        let moving = d.direction > 0 ? d.view : d.other
        let home: CGFloat = d.direction > 0 ? 0 : -view.bounds.width
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            moving.transform = CGAffineTransform(translationX: home, y: 0)
        } completion: { [weak self] _ in
            guard let self, let current = self.drag, current.other === d.other else { return }
            moving.layer.shadowOpacity = 0
            d.view.transform = .identity
            d.other.removeFromSuperview()
            self.drag = nil
        }
    }

    private func springBack(_ v: UIView) {
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) { v.transform = .identity }
    }

    /// Petit rebond quand il n'y a plus rien à tourner.
    func bump(_ side: CGFloat) {
        guard let current, !UIAccessibility.isReduceMotionEnabled else { return }
        UIView.animate(withDuration: 0.09) { current.transform = CGAffineTransform(translationX: 14 * side, y: 0) } completion: { _ in
            self.springBack(current)
        }
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is LinkView) && !(touch.view?.superview is LinkView)
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === pan else { return true }
        let v = pan.velocity(in: view)
        return !isZoomed && abs(v.x) > abs(v.y)
    }

    // MARK: Pédale, clavier, stylet

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let handled = presses.contains { press in
            guard let key = press.key, key.modifierFlags.isDisjoint(with: [.command, .control, .alternate]) else { return false }
            return delegate?.keyPressed(key.keyCode.rawValue) ?? false
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) { delegate?.pencilDoubleTapped() }
}
