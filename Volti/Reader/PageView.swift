import PencilKit
import UIKit

struct LinkMark: Equatable {
    var id: UUID
    var x: Double
    var y: Double
    var label: String
    var isReturn: Bool
}

/// Tout ce qu'une page affiche. Deux valeurs égales = rien à redessiner.
struct PageDisplay: Equatable {
    var page: PageRef
    var size: CGSize
    var crop: CropRect?
    var paper: Paper
    var layers: [UUID]
    /// Calque sur lequel le stylet écrit directement (`nil` = lecture seule).
    var active: UUID?
    var links: [LinkMark]
    var inkRevision: Int
    /// Systèmes trouvés sur la page (vide tant qu'on ne l'a pas analysée).
    var bands: [SystemBand] = []
}

/// Une page à l'écran : le PDF, l'encre des calques, le stylet, les renvois.
final class PageView: UIView, PKCanvasViewDelegate {
    enum Side { case center, leading, trailing }

    var side: Side = .center { didSet { if side != oldValue { setNeedsLayout() } } }
    var onLink: (UUID) -> Void = { _ in }
    var tool: PKTool = PKInkingTool(.pen, color: .black, width: 3) {
        didSet {
            canvas?.tool = tool
            if canvas != nil, needsWholeDrawing != holdsWholeDrawing { flush(); removeCanvas(); reload(); attachCanvas() }
        }
    }

    private(set) var display: PageDisplay?
    private(set) var geometry: PageGeometry?

    private let images: PageImages
    private let desk: InkDesk
    private let sheet = UIView()
    private let full = UIView()
    private let raster = UIImageView()
    private let under = UIImageView()
    private let activeInk = UIImageView()
    private let detail = UIImageView()
    private var linkViews: [LinkView] = []
    private lazy var glow = MeasureGlow()
    /// En écriture, la feuille ne porte que les nouveaux traits : les anciens restent dessinés par l'image, toujours complète.
    /// Pour gommer ou déplacer, elle porte tout le dessin et remplace l'image.
    private(set) var canvas: PKCanvasView?
    private var holdsWholeDrawing = false
    private var needsWholeDrawing: Bool { !(tool is PKInkingTool) }
    /// L'encre déjà là quand la feuille a été posée ; `saved` : la dernière version que cette vue a lue ou écrite.
    private var base = Data()
    private var saved = Data()
    private var savedCount = 0
    /// Premiers traits de la feuille que `base` contient déjà.
    private var inBase = 0
    private var saving: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    private var sharpening: Task<Void, Never>?
    private var isLoadingDrawing = false

    init(images: PageImages, desk: InkDesk) {
        self.images = images
        self.desk = desk
        super.init(frame: .zero)
        clipsToBounds = true
        sheet.clipsToBounds = true
        addSubview(sheet)
        sheet.addSubview(full)
        for v in [raster, under, activeInk, detail] {
            v.contentMode = .scaleToFill
            full.addSubview(v)
        }
        detail.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Contenu

    func show(_ new: PageDisplay) {
        guard new != display else { return }
        let old = display
        if let old, old.page.id != new.page.id || old.active != new.active { flush(); removeCanvas() }
        display = new
        backgroundColor = new.paper.color
        sheet.backgroundColor = new.paper.color
        overrideUserInterfaceStyle = new.paper.interfaceStyle
        if old?.links != new.links { rebuildLinks() }
        if old?.page.id != new.page.id { endSharpening() }
        accessibilityIdentifier = "page-\(new.page.source ?? -1)"
        if canvas != nil, let layer = new.active, saving == nil, desk.content(page: new.page.id, layer: layer).ink != saved {
            removeCanvas() // un autre appareil a changé cette page : on repart de sa version
            setNeedsLayout()
            layoutIfNeeded()
            reload()
            attachCanvas()
            return
        }
        setNeedsLayout()
        layoutIfNeeded()
        reload()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let display, bounds.width > 1, bounds.height > 1 else { return }
        let g = PageGeometry(page: .init(width: display.size.width, height: display.size.height), crop: display.crop,
                             area: .init(width: bounds.width, height: bounds.height))
        let x: CGFloat = switch side {
        case .center: (bounds.width - g.visible.width) / 2
        case .leading: 0
        case .trailing: bounds.width - g.visible.width
        }
        sheet.frame = CGRect(x: x, y: (bounds.height - g.visible.height) / 2, width: g.visible.width, height: g.visible.height)
        full.frame = CGRect(x: g.pageOrigin.x, y: g.pageOrigin.y, width: g.fullSize.width, height: g.fullSize.height)
        let region = frame(of: display.crop ?? .full, in: g)
        for v in [raster, under, activeInk] { v.frame = region }
        for v in linkViews { v.center = CGPoint(x: v.mark.x * g.fullSize.width, y: v.mark.y * g.fullSize.height) }
        if g != geometry {
            geometry = g
            placeCanvas()
            reload()
        }
    }

    private func frame(of region: CropRect, in g: PageGeometry) -> CGRect {
        CGRect(x: region.x * g.fullSize.width, y: region.y * g.fullSize.height,
               width: region.width * g.fullSize.width, height: region.height * g.fullSize.height)
    }

    private struct Requests {
        var page: ScoreDocument.Request
        var below: InkRenderer.Request?
        var active: InkRenderer.Request?
    }

    /// Les images nécessaires pour montrer une région de la page sur `width` points d'écran.
    private static func requests(for display: PageDisplay, region: CropRect, width: CGFloat, scale: CGFloat, desk: InkDesk, base: Data? = nil) -> Requests {
        let pixels = max(1, Int((width * max(scale, 1)).rounded(.up)))
        let page = ScoreDocument.Request(source: display.page.source, rotation: display.page.rotation, region: region,
                                         pixelWidth: pixels, paper: display.paper)
        var below: [LayerContent] = []
        var active = LayerContent()
        for layer in display.layers {
            var content = desk.content(page: display.page.id, layer: layer)
            if layer == display.active {
                active.ink = base ?? content.ink
                content.ink = Data()
            }
            if !content.isEmpty { below.append(content) }
        }
        func ink(_ contents: [LayerContent]) -> InkRenderer.Request? {
            contents.contains { !$0.isEmpty }
                ? InkRenderer.Request(contents: contents, pageSize: display.size, region: region, pixelWidth: pixels, paper: display.paper)
                : nil
        }
        return Requests(page: page, below: ink(below), active: ink([active]))
    }

    /// Affiche tout de suite ce qui est prêt, dessine le reste en arrière-plan.
    private func reload() {
        guard let display, let g = geometry else { return }
        let region = display.crop ?? .full
        let r = Self.requests(for: display, region: region, width: g.visible.width, scale: traitCollection.displayScale, desk: desk, base: canvas == nil ? nil : base)
        let page = r.page, below = r.below, active = r.active
        loading?.cancel()
        let hit = images.cached(page)
        if let hit { raster.image = hit }
        let belowHit = below.flatMap(images.cachedInk), activeHit = active.flatMap(images.cachedInk)
        if below == nil || belowHit != nil { under.image = belowHit }
        if active == nil || activeHit != nil { activeInk.image = activeHit }
        if hit != nil, below == nil || belowHit != nil, active == nil || activeHit != nil { return }
        loading = Task { [weak self, images] in
            if hit == nil {
                let image = await images.image(page)
                guard !Task.isCancelled else { return }
                self?.raster.image = image
            }
            if let below, belowHit == nil {
                let image = await images.ink(below)
                guard !Task.isCancelled else { return }
                self?.under.image = image
            }
            if let active, activeHit == nil {
                let image = await images.ink(active)
                guard !Task.isCancelled else { return }
                self?.activeInk.image = image
            }
        }
    }

    /// Prépare les images d'une page voisine, pour que la tourne soit immédiate.
    static func prefetch(_ display: PageDisplay, area: CGSize, scale: CGFloat, images: PageImages, desk: InkDesk) async {
        let g = PageGeometry(page: .init(width: display.size.width, height: display.size.height), crop: display.crop,
                             area: .init(width: area.width, height: area.height))
        let r = requests(for: display, region: display.crop ?? .full, width: g.visible.width, scale: scale, desk: desk)
        _ = await images.image(r.page)
        if let below = r.below { _ = await images.ink(below) }
        if let active = r.active { _ = await images.ink(active) }
    }

    // MARK: Stylet

    /// Pose la feuille d'écriture. Appelé une fois la page immobile, pour ne pas ralentir la tourne.
    func attachCanvas() {
        guard let display, let layer = display.active, display.layers.contains(layer), canvas == nil, geometry != nil else { return }
        let c = PKCanvasView(frame: full.bounds)
        c.backgroundColor = .clear
        c.isOpaque = false
        c.drawingPolicy = .pencilOnly
        c.isScrollEnabled = false
        c.showsVerticalScrollIndicator = false
        c.showsHorizontalScrollIndicator = false
        c.contentInsetAdjustmentBehavior = .never
        c.allowsKeyboardScrolling = false
        c.overrideUserInterfaceStyle = display.paper.interfaceStyle
        c.tool = tool
        c.delegate = self
        canvas = c
        full.insertSubview(c, aboveSubview: activeInk)
        placeCanvas()
        base = desk.content(page: display.page.id, layer: layer).ink
        saved = base
        savedCount = 0
        inBase = 0
        holdsWholeDrawing = needsWholeDrawing
        if holdsWholeDrawing {
            isLoadingDrawing = true
            c.drawing = InkRenderer.drawing(base) ?? PKDrawing()
            isLoadingDrawing = false
            if c.drawing.strokes.isEmpty { activeInk.isHidden = true }
        }
    }

    func detachCanvas() {
        flush()
        removeCanvas()
        reload()
    }

    private func removeCanvas() {
        canvas?.delegate = nil
        canvas?.removeFromSuperview()
        canvas = nil
        activeInk.isHidden = false
    }

    private func placeCanvas() {
        guard let canvas, let g = geometry else { return }
        canvas.frame = full.bounds
        canvas.minimumZoomScale = g.scale
        canvas.maximumZoomScale = g.scale
        canvas.zoomScale = g.scale
        canvas.contentSize = full.bounds.size
        canvas.contentOffset = .zero
    }

    func canvasViewDidFinishRendering(_ canvasView: PKCanvasView) { if holdsWholeDrawing { activeInk.isHidden = true } }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isLoadingDrawing else { return }
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Écrit les derniers traits sans attendre.
    func flush() {
        guard let pending = saving else { return }
        pending.cancel()
        saving = nil
        guard let canvas, let display, let layer = display.active else { return }
        let page = display.page.id
        let current = desk.content(page: page, layer: layer).ink
        let written = canvas.drawing.strokes
        var strokes = written
        if !holdsWholeDrawing {
            // La page a changé ailleurs entre-temps : on repart de sa version, qui contient nos traits déjà enregistrés.
            if current != saved { base = current; inBase = savedCount }
            strokes = (InkRenderer.drawing(base)?.strokes ?? []) + written.dropFirst(inBase)
        }
        savedCount = written.count
        // Noté avant d'enregistrer : enregistrer rafraîchit aussitôt cette vue.
        saved = strokes.isEmpty ? Data() : PKDrawing(strokes: strokes).dataRepresentation()
        desk.saveInk(saved, page: page, layer: layer)
    }

    // MARK: Zoom net

    /// Redessine en haute définition la partie visible d'une page agrandie.
    func sharpen(visible rect: CGRect, zoom: CGFloat) {
        guard let display, let g = geometry else { return }
        let inFull = convert(rect, to: full).intersection(full.bounds)
        guard inFull.width > 4, inFull.height > 4 else { return }
        let region = CropRect(x: inFull.minX / g.fullSize.width, y: inFull.minY / g.fullSize.height,
                              width: inFull.width / g.fullSize.width, height: inFull.height / g.fullSize.height)
        let r = Self.requests(for: display, region: region, width: inFull.width * zoom, scale: traitCollection.displayScale, desk: desk)
        sharpening?.cancel()
        sharpening = Task { [weak self, images] in
            guard let base = await images.document.render(r.page) else { return }
            var layers: [UIImage] = []
            for request in [r.below, r.active].compactMap({ $0 }) { if let i = await images.ink(request) { layers.append(i) } }
            guard !Task.isCancelled, let self else { return }
            let merged = layers.isEmpty ? base : UIGraphicsImageRenderer(size: base.size, format: base.imageRendererFormat).image { _ in
                base.draw(at: .zero)
                for i in layers { i.draw(in: CGRect(origin: .zero, size: base.size)) }
            }
            self.detail.frame = inFull
            self.detail.image = merged
            self.detail.isHidden = false
        }
    }

    func endSharpening() {
        sharpening?.cancel()
        detail.isHidden = true
        detail.image = nil
    }

    // MARK: Suivi

    /// Éclaire la mesure en cours, ou l'éteint.
    func light(_ mark: FollowMark?) {
        guard let mark, let g = geometry, mark.page == display?.page.id else {
            if glow.superview != nil { glow.removeFromSuperview() }
            return
        }
        if glow.superview == nil { full.insertSubview(glow, aboveSubview: raster) }
        glow.place(frame(of: mark.rect, in: g), progress: mark.progress)
    }

    /// Position dans la page (0...1) d'un point de cette vue.
    func position(at point: CGPoint) -> CGPoint? {
        guard let g = geometry, sheet.frame.contains(point) else { return nil }
        let p = convert(point, to: full)
        return CGPoint(x: p.x / g.fullSize.width, y: p.y / g.fullSize.height)
    }

    // MARK: Renvois

    private func rebuildLinks() {
        linkViews.forEach { $0.removeFromSuperview() }
        linkViews = (display?.links ?? []).map { mark in
            let v = LinkView(mark: mark)
            v.addAction(UIAction { [weak self] _ in self?.onLink(mark.id) }, for: .touchUpInside)
            full.addSubview(v)
            return v
        }
    }

    /// Le point (dans cette vue) tombe-t-il sur un renvoi ?
    func hasLink(at point: CGPoint) -> Bool {
        linkViews.contains { $0.frame.insetBy(dx: -6, dy: -6).contains(convert(point, to: full)) }
    }
}

/// La mesure en cours : un fond bleu léger, et un trait qui avance avec la musique.
final class MeasureGlow: UIView {
    private let line = UIView()

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = UIColor.crayonBleu.withAlphaComponent(0.16)
        layer.cornerRadius = 6
        line.backgroundColor = .crayonBleu
        line.layer.cornerRadius = 1
        addSubview(line)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func place(_ rect: CGRect, progress: Double) {
        frame = rect.insetBy(dx: 0, dy: -max(6, rect.height * 0.08))
        line.frame = CGRect(x: max(bounds.width * progress - 1, 0), y: 0, width: 2, height: bounds.height)
    }
}

/// Un renvoi posé sur la page : une pastille avec la page visée.
final class LinkView: UIControl {
    let mark: LinkMark

    init(mark: LinkMark) {
        self.mark = mark
        super.init(frame: CGRect(x: 0, y: 0, width: 54, height: 44))
        let pill = UIView(frame: CGRect(x: 2, y: 8, width: 50, height: 28))
        pill.backgroundColor = UIColor.crayonBleu.withAlphaComponent(0.92)
        pill.layer.cornerRadius = 14
        pill.isUserInteractionEnabled = false
        addSubview(pill)
        let icon = UIImageView(image: UIImage(systemName: mark.isReturn ? "arrow.uturn.backward" : "arrow.turn.down.right"))
        icon.tintColor = .systemBackground
        icon.contentMode = .scaleAspectFit
        icon.frame = CGRect(x: 7, y: 7, width: 14, height: 14)
        pill.addSubview(icon)
        let label = UILabel(frame: CGRect(x: 23, y: 0, width: 24, height: 28))
        label.text = mark.label
        label.font = .monospacedDigitSystemFont(ofSize: 14, weight: .bold)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.textColor = .systemBackground
        pill.addSubview(label)
        isAccessibilityElement = true
        accessibilityLabel = "Renvoi vers la page \(mark.label)"
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.55 : 1 } }
}
