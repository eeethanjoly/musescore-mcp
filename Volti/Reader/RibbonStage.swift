import UIKit

/// Un morceau du ruban : un système, ou une page entière si l'on n'y a pas trouvé de portées.
struct RibbonSlice: Equatable {
    var page: Int
    var region: CropRect
    /// Place dans le ruban, en points.
    var frame: CGRect
}

/// Le ruban : tous les systèmes mis bout à bout, en grand, sans jamais tourner de page.
final class RibbonStage: PedalController, RollingStage, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    weak var delegate: StageDelegate?
    var onPage: (Int) -> Void = { _ in }

    private let images: PageImages
    private let desk: InkDesk
    private let scroll = UIScrollView()
    private let glow = MeasureGlow()
    private var state: StageState?
    private var slices: [RibbonSlice] = []
    private var visible: [Int: RibbonTile] = [:]
    private var builtFor = CGSize.zero
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var exactX: CGFloat?
    private var isReporting = false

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
        scroll.showsVerticalScrollIndicator = false
        scroll.allowsKeyboardScrolling = false
        scroll.alwaysBounceHorizontal = true
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        scroll.panGestureRecognizer.allowedTouchTypes = fingers
        view.addSubview(scroll)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        for g in [tap, hold] { g.allowedTouchTypes = fingers; view.addGestureRecognizer(g) }
        tap.require(toFail: hold)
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
            rebuild(keeping: state?.position.page)
        }
        delegate?.viewportChanged(view.bounds.size)
    }

    // MARK: Contenu

    func apply(_ new: StageState, direction: Int) {
        let old = state
        guard new != old else { return }
        state = new
        view.backgroundColor = new.paper.color
        scroll.indicatorStyle = new.paper == .night ? .white : .black
        guard view.bounds.width > 1 else { return }
        if old?.displays != new.displays || old?.paper != new.paper { rebuild(keeping: new.position.page) }
        if let old, old.position != new.position, !isReporting { jump(to: new.position.page, animated: new.animate) }
    }

    func flush() {}

    /// - Parameter height: hauteur de l'écran.
    static func layout(_ displays: [PageDisplay], width: CGFloat, height: CGFloat) -> [RibbonSlice] {
        guard width > 1, height > 1 else { return [] }
        let pieces = displays.enumerated().flatMap { index, d -> [(page: Int, region: CropRect, points: CGSize, staff: CGFloat)] in
            let crop = d.crop ?? .full
            func piece(_ top: Double, _ bottom: Double, staff: Double) -> (page: Int, region: CropRect, points: CGSize, staff: CGFloat) {
                (index, CropRect(x: crop.x, y: top, width: crop.width, height: bottom - top),
                 CGSize(width: d.size.width * crop.width, height: d.size.height * (bottom - top)), CGFloat(staff - top) * d.size.height)
            }
            return d.bands.isEmpty ? [piece(crop.y, crop.y + crop.height, staff: crop.y)] : d.bands.map { piece($0.top, $0.bottom, staff: $0.staffTop) }
        }
        let lines = pieces.filter { !displays[$0.page].bands.isEmpty }
        guard let widest = (lines.isEmpty ? pieces : lines).map(\.points.width).max(), let tallest = (lines.isEmpty ? pieces : lines).map(\.points.height).max() else { return [] }
        // Presque deux fois plus grand qu'en page entière, sans dépasser la hauteur de l'écran.
        let scale = min(min(width, height) / widest * 1.9, height * 0.72 / tallest)
        let staff = lines.map(\.staff).max() ?? 0
        let top = (height - tallest * scale) / 2
        var x: CGFloat = width * 0.04
        return pieces.map { p in
            let isLine = !displays[p.page].bands.isEmpty
            let s = isLine ? scale : min(scale, height * 0.9 / p.points.height)
            let size = CGSize(width: (p.points.width * s).rounded(), height: (p.points.height * s).rounded())
            // Les portées restent à la même hauteur d'un système à l'autre.
            let y = isLine ? top + (staff - p.staff) * s : (height - size.height) / 2
            defer { x += size.width + 10 }
            return RibbonSlice(page: p.page, region: p.region, frame: CGRect(origin: CGPoint(x: x, y: y.rounded()), size: size))
        }
    }

    private func rebuild(keeping page: Int?) {
        guard let state else { return }
        // Le même système reste sous les yeux quand la page est réanalysée ou la fenêtre redimensionnée.
        let anchor = slices.isEmpty ? nil : reading().map { (page: slices[$0].page, y: slices[$0].region.y) }
        slices = Self.layout(state.displays, width: view.bounds.width, height: view.bounds.height)
        visible.values.forEach { $0.removeFromSuperview() }
        visible.removeAll()
        scroll.contentSize = CGSize(width: (slices.last?.frame.maxX ?? 0) + view.bounds.width * 0.04, height: view.bounds.height)
        if let anchor, builtFor == view.bounds.size, anchor.page == page,
           let i = slices.lastIndex(where: { $0.page == anchor.page && $0.region.y <= anchor.y + 0.001 }) {
            scroll.contentOffset.x = clamp(slices[i].frame.minX - 10)
        } else if let page { jump(to: page, animated: false) }
        builtFor = view.bounds.size
        tile()
    }

    private func tile() {
        guard let state else { return }
        let window = scroll.bounds.insetBy(dx: -scroll.bounds.width * 0.9, dy: 0)
        let wanted = Set(slices.indices.filter { slices[$0].frame.maxX > window.minX && slices[$0].frame.minX < window.maxX })
        for (i, v) in visible where !wanted.contains(i) { v.removeFromSuperview(); visible[i] = nil }
        for i in wanted where visible[i] == nil {
            let v = RibbonTile(slice: slices[i], display: state.displays[slices[i].page], images: images, desk: desk, scale: traitCollection.displayScale)
            scroll.insertSubview(v, at: 0)
            visible[i] = v
        }
    }

    // MARK: Avancer

    private func clamp(_ x: CGFloat) -> CGFloat { min(max(x, 0), max(scroll.contentSize.width - scroll.bounds.width, 0)) }

    /// Le système qu'on est en train de lire.
    private func reading() -> Int? {
        let probe = scroll.contentOffset.x + scroll.bounds.width * 0.3
        return slices.firstIndex { $0.frame.maxX > probe } ?? slices.indices.last
    }

    func step(_ direction: Int) -> Bool {
        let x = scroll.contentOffset.x, target = clamp(x + CGFloat(direction) * scroll.bounds.width * 0.8)
        guard abs(target - x) > 2 else { return false }
        glide(to: target)
        return true
    }

    private func glide(to x: CGFloat) {
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.35, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.scroll.contentOffset.x = x
        } completion: { _ in self.report() }
    }

    private func jump(to page: Int, animated: Bool) {
        guard let s = slices.first(where: { $0.page == page }) else { return }
        let x = clamp(s.frame.minX - 10)
        if animated { glide(to: x) } else { scroll.contentOffset.x = x; tile() }
    }

    private func report() {
        tile()
        guard let i = reading(), slices[i].page != state?.position.page else { return }
        state?.position = ReadingPosition(page: slices[i].page)
        isReporting = true
        onPage(slices[i].page)
        isReporting = false
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { tile() }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { report() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { report() } }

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
        guard lastTick > 0, !scroll.isTracking, !scroll.isDecelerating else { exactX = nil; return }
        let shown = scroll.contentOffset.x
        let from = exactX.flatMap { abs($0 - shown) < 1 ? $0 : nil } ?? shown
        // Une ligne est bien plus longue qu'une page n'est haute : le ruban va plus vite pour la même musique.
        let x = clamp(from + autoScroll * 5 * (l.timestamp - lastTick))
        exactX = x
        scroll.contentOffset.x = x
        report()
        if x >= clamp(.greatestFiniteMagnitude) { delegate?.turn(0) }
    }

    // MARK: Suivi

    func light(_ mark: FollowMark?) {
        guard let mark, let state, let page = state.displays.firstIndex(where: { $0.page.id == mark.page }),
              let slice = slices.first(where: { $0.page == page && mark.rect.y + mark.rect.height / 2 >= $0.region.y && mark.rect.y + mark.rect.height / 2 <= $0.region.y + $0.region.height }) else {
            glow.removeFromSuperview()
            return
        }
        let f = slice.frame, r = slice.region
        let rect = CGRect(x: f.minX + CGFloat((mark.rect.x - r.x) / r.width) * f.width, y: f.minY + CGFloat((mark.rect.y - r.y) / r.height) * f.height,
                          width: CGFloat(mark.rect.width / r.width) * f.width, height: CGFloat(mark.rect.height / r.height) * f.height)
        if glow.superview == nil { scroll.addSubview(glow) }
        glow.place(rect, progress: mark.progress)
        guard !scroll.isTracking, !scroll.isDecelerating else { return }
        // Le point joué reste au tiers de l'écran : la musique vient vers les yeux.
        let target = clamp(rect.minX + rect.width * mark.progress - scroll.bounds.width * 0.35)
        if abs(target - scroll.contentOffset.x) > scroll.bounds.width * 0.6 { glide(to: target) } else { scroll.contentOffset.x = target }
        report()
    }

    // MARK: Toucher, pédale

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        guard let state else { return }
        let x = g.location(in: view).x / max(view.bounds.width, 1)
        if x < state.tapZone { delegate?.turn(-1) } else if x > 1 - state.tapZone { delegate?.turn(1) } else { delegate?.toggleChrome() }
    }

    @objc private func held(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began, let state else { return }
        let p = g.location(in: scroll)
        guard let s = slices.first(where: { $0.frame.contains(p) }) else { return }
        delegate?.held(page: state.displays[s.page].page.id,
                       at: CGPoint(x: s.region.x + (p.x - s.frame.minX) / s.frame.width * s.region.width, y: s.region.y + (p.y - s.frame.minY) / s.frame.height * s.region.height))
    }

    override func pedal(_ code: Int) -> Bool { delegate?.keyPressed(code) ?? false }
}

/// L'image d'un système, avec les annotations.
private final class RibbonTile: UIView {
    private var loading: Task<Void, Never>?

    init(slice: RibbonSlice, display: PageDisplay, images: PageImages, desk: InkDesk, scale: CGFloat) {
        super.init(frame: slice.frame)
        let paper = UIImageView(frame: bounds), ink = UIImageView(frame: bounds)
        addSubview(paper)
        addSubview(ink)
        let pixels = Int((slice.frame.width * max(scale, 1)).rounded(.up))
        let page = ScoreDocument.Request(source: display.page.source, rotation: display.page.rotation, region: slice.region, pixelWidth: pixels, paper: display.paper)
        let contents = display.layers.map { desk.content(page: display.page.id, layer: $0) }.filter { !$0.isEmpty }
        let notes = contents.isEmpty ? nil : InkRenderer.Request(contents: contents, pageSize: display.size, region: slice.region, pixelWidth: pixels, paper: display.paper)
        paper.image = images.cached(page)
        ink.image = notes.flatMap(images.cachedInk)
        loading = Task {
            if paper.image == nil { paper.image = await images.image(page) }
            if let notes, ink.image == nil, !Task.isCancelled { ink.image = await images.ink(notes) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        if newSuperview == nil { loading?.cancel() }
    }
}
