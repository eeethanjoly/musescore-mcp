import PencilKit
import UIKit

/// Le défilement continu : toutes les pages les unes sous les autres, à la largeur de l'écran.
/// Une pédale avance de presque un écran, sans jamais sauter un système.
final class ScrollStage: PedalController, RollingStage, UIScrollViewDelegate, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
    weak var delegate: StageDelegate?
    /// Prévient le lecteur quand la page du haut change au doigt.
    var onPage: (Int) -> Void = { _ in }

    private let images: PageImages
    private let desk: InkDesk
    private let scroll = UIScrollView()
    private var state: StageState?
    private var frames: [CGRect] = []
    private var visible: [Int: PageView] = [:]
    private var width: CGFloat = 0
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    /// Position exacte du défilement automatique : UIScrollView arrondit la sienne au pixel, ce qui figerait les vitesses lentes.
    private var exactY: CGFloat?
    private var isProgrammatic = false
    /// Ligne déjà amenée à l'écran par le suivi.
    private var litLine: CGFloat?

    /// Défilement automatique, en points par seconde (0 = arrêté).
    var autoScroll: Double = 0 { didSet { updateAutoScroll() } }

    init(images: PageImages, desk: InkDesk) {
        self.images = images
        self.desk = desk
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "scene"
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.allowsKeyboardScrolling = false
        scroll.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue),
                                                         NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        view.addSubview(scroll)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        tap.delegate = self
        view.addGestureRecognizer(tap)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.allowedTouchTypes = tap.allowedTouchTypes
        hold.delegate = self
        view.addGestureRecognizer(hold)
        tap.require(toFail: hold)
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        view.addInteraction(pencil)
    }

    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        link?.invalidate()
        link = nil
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.width > 1 else { return }
        if scroll.frame != view.bounds {
            scroll.frame = view.bounds
            layoutPages()
            if let state { jump(to: state.position.page, animated: false) }
        }
        delegate?.viewportChanged(view.bounds.size)
    }

    func apply(_ new: StageState, direction: Int) {
        let old = state
        guard new != old else { return }
        state = new
        view.backgroundColor = new.paper.color
        scroll.backgroundColor = new.paper.color
        scroll.indicatorStyle = new.paper == .night ? .white : .black
        guard view.bounds.width > 1 else { return }
        if old?.displays.map(\.size) != new.displays.map(\.size) || old?.displays.map(\.crop) != new.displays.map(\.crop) {
            layoutPages()
        }
        tile()
        for (i, v) in visible where new.displays.indices.contains(i) {
            v.tool = PencilTools.tool(new.tool)
            v.show(new.displays[i])
        }
        if old == nil || (old?.position != new.position && !isProgrammatic) { jump(to: new.position.page, animated: old != nil && new.animate) }
    }

    func flush() { visible.values.forEach { $0.flush() } }

    /// Avance ou recule d'un écran, en s'arrêtant toujours au début d'un système. Renvoie `false` au bout.
    func step(_ direction: Int) -> Bool {
        let maxY = max(scroll.contentSize.height - scroll.bounds.height, 0)
        let y = scroll.contentOffset.y
        if direction > 0, y >= maxY - 2 { return false }
        if direction < 0, y <= 2 { return false }
        glide(to: min(max(target(from: y, direction: direction), 0), maxY))
        return true
    }

    private func glide(to y: CGFloat) {
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.35, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.scroll.contentOffset.y = y
        } completion: { _ in self.report() }
    }

    private func target(from y: CGFloat, direction: Int) -> CGFloat {
        let h = scroll.bounds.height, plain = y + CGFloat(direction) * h * 0.85
        let lines = systems(near: y)
        if direction > 0 {
            // Le premier système qu'on ne voyait pas en entier passe en haut.
            guard let next = lines.first(where: { $0.upperBound > y + h - 2 }), next.lowerBound > y + h * 0.25 else { return plain }
            return next.lowerBound
        }
        guard let first = lines.first(where: { $0.lowerBound >= y - 2 }), let start = lines.first(where: { $0.lowerBound >= first.lowerBound - h }),
              start.lowerBound < y - h * 0.25 else { return plain }
        return start.lowerBound
    }

    /// Hauteurs des systèmes autour de l'écran, dans le contenu.
    private func systems(near y: CGFloat) -> [ClosedRange<CGFloat>] {
        guard let state else { return [] }
        let h = scroll.bounds.height
        return frames.indices.filter { frames[$0].maxY > y - h * 2 && frames[$0].minY < y + h * 3 }.flatMap { i -> [ClosedRange<CGFloat>] in
            let d = state.displays[i], crop = d.crop ?? .full, f = frames[i]
            func place(_ v: Double) -> CGFloat { f.minY + CGFloat((v - crop.y) / crop.height) * f.height }
            return d.bands.map { place($0.top)...place($0.bottom) }
        }
    }

    /// La mesure en cours reste dans le haut de l'écran.
    func light(_ mark: FollowMark?) {
        visible.values.forEach { $0.light(mark) }
        guard let mark, let state, !scroll.isTracking, !scroll.isDecelerating,
              let i = state.displays.firstIndex(where: { $0.page.id == mark.page }) else { litLine = nil; return }
        let crop = state.displays[i].crop ?? .full, f = frames[i]
        let top = f.minY + CGFloat((mark.rect.y - crop.y) / crop.height) * f.height
        guard litLine.map({ abs($0 - top) > 2 }) ?? true else { return }
        litLine = top
        let y = scroll.contentOffset.y, h = scroll.bounds.height
        if top < y + h * 0.06 || top + CGFloat(mark.rect.height / crop.height) * f.height > y + h * 0.62 {
            glide(to: min(max(top - h * 0.14, 0), max(scroll.contentSize.height - h, 0)))
        }
    }

    private func layoutPages() {
        guard let state else { return }
        width = view.bounds.width
        var y: CGFloat = 0
        frames = state.displays.map { d in
            let crop = d.crop ?? .full
            let ratio = (d.size.height * crop.height) / max(d.size.width * crop.width, 1)
            let f = CGRect(x: 0, y: y, width: width, height: (width * ratio).rounded())
            y = f.maxY + 6
            return f
        }
        scroll.contentSize = CGSize(width: width, height: max(y - 6, 0))
        visible.values.forEach { $0.flush(); $0.removeFromSuperview() }
        visible.removeAll()
        tile()
    }

    /// Ne garde en mémoire que les pages proches de l'écran.
    private func tile() {
        guard let state, !frames.isEmpty else { return }
        let window = scroll.bounds.insetBy(dx: 0, dy: -scroll.bounds.height * 0.75)
        let wanted = Set(frames.indices.filter { frames[$0].intersects(window) })
        for (i, v) in visible where !wanted.contains(i) {
            v.flush()
            v.removeFromSuperview()
            visible[i] = nil
        }
        for i in wanted where visible[i] == nil && state.displays.indices.contains(i) {
            let v = PageView(images: images, desk: desk)
            v.frame = frames[i]
            v.tool = PencilTools.tool(state.tool)
            v.onLink = { [weak self] in self?.delegate?.openLink($0) }
            scroll.addSubview(v)
            v.show(state.displays[i])
            visible[i] = v
        }
        if !scroll.isDragging, !scroll.isDecelerating, autoScroll == 0, state.pencilWrites {
            visible.values.forEach { $0.attachCanvas() }
        }
    }

    private func jump(to page: Int, animated: Bool) {
        guard frames.indices.contains(page) else { return }
        let maxY = max(scroll.contentSize.height - scroll.bounds.height, 0)
        scroll.setContentOffset(CGPoint(x: 0, y: min(frames[page].minY, maxY)), animated: animated)
        tile()
    }

    /// La page « courante » est celle qui occupe le haut de l'écran.
    private func report() {
        tile()
        let probe = scroll.contentOffset.y + scroll.bounds.height * 0.3
        guard let page = frames.firstIndex(where: { $0.maxY > probe }) ?? frames.indices.last, page != state?.position.page else { return }
        state?.position = ReadingPosition(page: page)
        isProgrammatic = true
        onPage(page)
        isProgrammatic = false
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { tile() }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { report() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { report() } }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { report() }

    // MARK: Défilement automatique

    private func updateAutoScroll() {
        if autoScroll > 0, link == nil {
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            lastTick = 0
            link = l
        } else if autoScroll == 0 {
            link?.invalidate()
            link = nil
            report()
        }
    }

    @objc private func tick(_ l: CADisplayLink) {
        defer { lastTick = l.timestamp }
        guard lastTick > 0, !scroll.isTracking, !scroll.isDecelerating else { exactY = nil; return }
        let maxY = max(scroll.contentSize.height - scroll.bounds.height, 0)
        let shown = scroll.contentOffset.y
        let from = exactY.flatMap { abs($0 - shown) < 1 ? $0 : nil } ?? shown
        let y = min(from + autoScroll * (l.timestamp - lastTick), maxY)
        exactY = y
        scroll.contentOffset.y = y
        if y >= maxY { delegate?.turn(0) }
    }

    // MARK: Toucher, pédale

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard let state else { return }
        let p = g.location(in: scroll)
        if visible.values.contains(where: { $0.hasLink(at: scroll.convert(p, to: $0)) }) { return }
        let x = g.location(in: view).x / max(view.bounds.width, 1)
        if x < state.tapZone { delegate?.turn(-1) } else if x > 1 - state.tapZone { delegate?.turn(1) } else { delegate?.toggleChrome() }
    }

    @objc private func held(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let view = visible.values.first(where: { $0.bounds.contains(g.location(in: $0)) }),
              let id = view.display?.page.id, let p = view.position(at: g.location(in: view)) else { return }
        delegate?.held(page: id, at: p)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is LinkView) && !(touch.view?.superview is LinkView)
    }

    override func pedal(_ code: Int) -> Bool { delegate?.keyPressed(code) ?? false }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) { delegate?.pencilDoubleTapped() }
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) { if squeeze.phase == .ended { delegate?.pencilSqueezed() } }
}
