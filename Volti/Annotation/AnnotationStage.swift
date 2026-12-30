import PencilKit
import SwiftUI
import UIKit

enum AnnotationTool: String, CaseIterable, Identifiable {
    case pencil, symbols, text, links
    var id: String { rawValue }

    var label: String {
        switch self {
        case .pencil: "Stylet"
        case .symbols: "Symboles"
        case .text: "Texte"
        case .links: "Renvois"
        }
    }

    var icon: String {
        switch self {
        case .pencil: "pencil.tip"
        case .symbols: "music.note"
        case .text: "textformat"
        case .links: "arrow.turn.down.right"
        }
    }
}

/// L'état du mode annotation, partagé entre la barre (SwiftUI) et la page (UIKit).
@MainActor @Observable
final class AnnotationModel {
    var tool: AnnotationTool = .pencil
    var layer: UUID
    var fingerDraws = false
    var symbol: Symbol = SymbolFamily.all[0].symbols[1]
    var family = SymbolFamily.all[0].name
    var color = "D8402B"
    var selection: Stamp?
    var canUndo = false
    var canRedo = false
    /// Texte en cours de saisie : un nouveau (à cet endroit) ou un existant.
    var editing: TextEdit?
    var newLink: LinkSpot?

    struct TextEdit: Identifiable { var id = UUID(); var stamp: Stamp; var isNew: Bool }
    struct LinkSpot: Identifiable { var id = UUID(); var x: Double; var y: Double }

    @ObservationIgnored weak var stage: AnnotationStage?

    init(layer: UUID) { self.layer = layer }

    /// Annotations copiées d'une page, à coller sur une autre.
    static var copied: LayerContent?

    static let colors = ["D8402B", "2A4B9B", "1A1D24", "1E8A5A", "8A3FB0", "E08A00"]
}

/// Une page, en grand, pour écrire dessus. On zoome à deux doigts, l'encre reste nette.
final class AnnotationStage: UIViewController, PKCanvasViewDelegate, PKToolPickerObserver {
    private let reader: ReaderModel
    private let model: AnnotationModel
    private let images: PageImages
    private let desk: InkDesk
    private(set) var page: PageRef
    private var pageSize: CGSize

    private let backdrop = UIImageView()
    private let below = UIImageView()
    private let detail = UIImageView()
    private let canvas = PKCanvasView()
    private let board = StampBoard()
    private let picker: PKToolPicker
    private var links: [LinkView] = []
    private var saving: Task<Void, Never>?
    private var drawing: Task<Void, Never>?
    private var sharpening: Task<Void, Never>?
    private var isLoading = false
    private var lastSize = CGSize.zero
    private var applied: (layer: UUID, tool: AnnotationTool, finger: Bool)?
    private let history = UndoManager()

    init(reader: ReaderModel, model: AnnotationModel, page: PageRef, images: PageImages, desk: InkDesk) {
        self.reader = reader
        self.model = model
        self.page = page
        self.images = images
        self.desk = desk
        pageSize = images.document.size(of: page)
        picker = Self.makePicker()
        super.init(nibName: nil, bundle: nil)
        model.stage = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Les deux mines du crayon bicolore d'abord, puis le reste.
    private static func makePicker() -> PKToolPicker {
        if #available(iOS 18.0, *) {
            return PKToolPicker(toolItems: [
                PKToolPickerInkingItem(type: .pen, color: UIColor(hex: 0xD8402B), width: 3, identifier: "volti.rouge"),
                PKToolPickerInkingItem(type: .pen, color: UIColor(hex: 0x2A4B9B), width: 3, identifier: "volti.bleu"),
                PKToolPickerInkingItem(type: .pencil, color: UIColor(hex: 0x1A1D24), width: 3, identifier: "volti.mine"),
                PKToolPickerInkingItem(type: .marker, color: UIColor(hex: 0xFFD54A), width: 18, identifier: "volti.surligneur"),
                PKToolPickerEraserItem(type: .vector),
                PKToolPickerLassoItem(),
                PKToolPickerRulerItem(),
            ])
        }
        return PKToolPicker()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let paper = reader.app.preferences.value.paper
        view.backgroundColor = paper.color
        view.clipsToBounds = true
        view.accessibilityIdentifier = "annotation"
        for v in [backdrop, below, detail] { v.contentMode = .scaleToFill; view.addSubview(v) }
        detail.isHidden = true
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.overrideUserInterfaceStyle = paper.interfaceStyle
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.alwaysBounceVertical = false
        canvas.alwaysBounceHorizontal = false
        canvas.bouncesZoom = true
        canvas.allowsKeyboardScrolling = false
        canvas.delegate = self
        view.addSubview(canvas)
        board.paper = paper
        board.bounds = CGRect(origin: .zero, size: pageSize)
        board.layer.anchorPoint = .zero
        canvas.addSubview(board)
        board.onTap = { [weak self] in self?.boardTapped($0) }
        board.onChange = { [weak self] in self?.commit($0, name: "Déplacer") }
        board.onSelect = { [weak self] id in
            guard let self else { return }
            model.selection = board.stamps.first { $0.id == id }
        }
        picker.addObserver(canvas)
        picker.addObserver(self)
        picker.colorUserInterfaceStyle = paper.interfaceStyle
        load()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.size != lastSize, view.bounds.width > 1 else { return }
        lastSize = view.bounds.size
        canvas.frame = view.bounds
        fit()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        flush()
        picker.setVisible(false, forFirstResponder: canvas)
        canvas.resignFirstResponder()
    }

    // MARK: Contenu

    func show(_ new: PageRef) {
        guard new != page else { return }
        flush()
        page = new
        pageSize = images.document.size(of: new)
        board.selection = nil
        board.bounds = CGRect(origin: .zero, size: pageSize)
        history.removeAllActions()
        canvas.undoManager?.removeAllActions()
        load()
        fit()
        updateUndo()
    }

    /// Répercute un changement de calque, d'outil ou de réglage.
    func refresh() {
        let wanted = (layer: model.layer, tool: model.tool, finger: model.fingerDraws)
        guard applied == nil || applied! != wanted else { rebuildLinks(); return }
        if let applied, applied.layer != wanted.layer { flush(); self.applied = wanted; load() }
        if applied?.tool != wanted.tool { board.selection = nil }
        applied = wanted
        let writes = model.tool == .pencil
        canvas.drawingGestureRecognizer.isEnabled = writes
        canvas.drawingPolicy = model.fingerDraws ? .anyInput : .pencilOnly
        canvas.panGestureRecognizer.minimumNumberOfTouches = writes && model.fingerDraws ? 2 : 1
        board.isUserInteractionEnabled = !writes
        picker.setVisible(writes, forFirstResponder: canvas)
        canvas.becomeFirstResponder()
        rebuildLinks()
    }

    private func load() {
        isLoading = true
        let content = desk.content(page: page.id, layer: model.layer)
        canvas.drawing = InkRenderer.drawing(content.ink) ?? PKDrawing()
        board.stamps = content.stamps
        isLoading = false
        rebuildLinks()
        let paper = reader.app.preferences.value.paper
        let width = max(view.bounds.width, 400)
        let pixels = Int(min(width * 1.6, 1800) * traitCollection.displayScale)
        let request = ScoreDocument.Request(source: page.source, rotation: page.rotation, region: .full, pixelWidth: min(pixels, 3200), paper: paper)
        let others = (reader.score?.layers ?? []).filter { $0.isVisible && $0.id != model.layer }
            .map { desk.content(page: page.id, layer: $0.id) }
        let ink = InkRenderer.Request(contents: others, pageSize: pageSize, region: .full, pixelWidth: min(pixels, 2400), paper: paper)
        detail.isHidden = true
        backdrop.image = images.cached(request)
        below.image = nil
        drawing?.cancel()
        drawing = Task { [weak self, images] in
            let picture = await images.image(request)
            guard !Task.isCancelled else { return }
            self?.backdrop.image = picture
            let layer = others.contains { !$0.isEmpty } ? await images.ink(ink) : nil
            guard !Task.isCancelled else { return }
            self?.below.image = layer
        }
    }

    /// Même cadrage qu'en lecture : la musique ne bouge pas quand on se met à écrire.
    private func fit() {
        guard pageSize.width > 1, canvas.bounds.width > 1 else { return }
        let whole = min(canvas.bounds.width / pageSize.width, canvas.bounds.height / pageSize.height)
        let g = PageGeometry(page: .init(width: pageSize.width, height: pageSize.height), crop: reader.crop(for: page),
                             area: .init(width: canvas.bounds.width, height: canvas.bounds.height))
        canvas.minimumZoomScale = whole
        canvas.maximumZoomScale = whole * 8
        canvas.zoomScale = g.scale
        canvas.contentSize = CGSize(width: pageSize.width * g.scale, height: pageSize.height * g.scale)
        center()
        let crop = g.crop
        canvas.contentOffset = CGPoint(x: crop.x * canvas.contentSize.width - (canvas.bounds.width - g.visible.width) / 2,
                                       y: crop.y * canvas.contentSize.height - (canvas.bounds.height - g.visible.height) / 2)
        track()
    }

    private func center() {
        let content = CGSize(width: pageSize.width * canvas.zoomScale, height: pageSize.height * canvas.zoomScale)
        let x = max((canvas.bounds.width - content.width) / 2, 0), y = max((canvas.bounds.height - content.height) / 2, 0)
        // Un peu de marge sous la palette d'outils, pour écrire en bas de page.
        canvas.contentInset = UIEdgeInsets(top: max(y, 76), left: x, bottom: max(y, 120), right: x)
    }

    /// La page suit la feuille d'écriture au pixel près.
    private func track() {
        let z = canvas.zoomScale, o = canvas.contentOffset
        let f = CGRect(x: -o.x, y: -o.y, width: pageSize.width * z, height: pageSize.height * z)
        backdrop.frame = f
        below.frame = f
        board.transform = CGAffineTransform(scaleX: z, y: z)
        board.layer.position = .zero
        board.zoom = z
        for l in links { l.center = CGPoint(x: f.minX + l.mark.x * f.width, y: f.minY + l.mark.y * f.height) }
        if !detail.isHidden, let r = detailRegion {
            detail.frame = CGRect(x: f.minX + r.x * f.width, y: f.minY + r.y * f.height, width: r.width * f.width, height: r.height * f.height)
        }
    }

    private var detailRegion: CropRect?

    private func sharpen() {
        sharpening?.cancel()
        let f = backdrop.frame
        let shown = f.intersection(view.bounds)
        guard let picture = backdrop.image, shown.width > 8, f.width * traitCollection.displayScale > picture.size.width * 1.15 else {
            detail.isHidden = true
            return
        }
        let region = CropRect(x: (shown.minX - f.minX) / f.width, y: (shown.minY - f.minY) / f.height,
                              width: shown.width / f.width, height: shown.height / f.height)
        let request = ScoreDocument.Request(source: page.source, rotation: page.rotation, region: region,
                                            pixelWidth: Int(shown.width * traitCollection.displayScale), paper: reader.app.preferences.value.paper)
        sharpening = Task { [weak self, images] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let image = await images.document.render(request), !Task.isCancelled, let self else { return }
            self.detail.image = image
            self.detailRegion = region
            self.detail.isHidden = false
            self.track()
        }
    }

    // MARK: Encre

    func scrollViewDidScroll(_ scrollView: UIScrollView) { track() }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { center(); track() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { sharpen() }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { sharpen() }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { sharpen() } }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isLoading else { return }
        updateUndo()
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        guard let pending = saving else { return }
        pending.cancel()
        saving = nil
        desk.saveInk(canvas.drawing, page: page.id, layer: applied?.layer ?? model.layer)
    }

    /// L'outil choisi ici est aussi celui du stylet en lecture.
    private func remember(_ tool: PKTool) {
        let old = reader.app.preferences.value.tool
        reader.app.preferences.value.tool = PencilTools.saved(tool, previous: old)
    }

    @available(iOS 18.0, *)
    func toolPickerSelectedToolItemDidChange(_ toolPicker: PKToolPicker) {
        if let item = toolPicker.selectedToolItem as? PKToolPickerInkingItem { remember(item.inkingTool) }
    }

    func toolPickerSelectedToolDidChange(_ toolPicker: PKToolPicker) {
        if #available(iOS 18.0, *) { return }
        remember(toolPicker.selectedTool)
    }

    // MARK: Symboles

    private func boardTapped(_ tap: StampBoard.Tap) {
        switch (model.tool, tap) {
        case let (.symbols, .empty(p)):
            let s = Stamp(kind: model.symbol.kind, x: p.x, y: p.y, size: model.symbol.size, color: model.color)
            commit(board.stamps + [s], name: "Poser")
        case let (.text, .empty(p)):
            model.editing = .init(stamp: Stamp(kind: .text(""), x: p.x, y: p.y, size: 16, color: model.color), isNew: true)
        case let (_, .stamp(s)):
            if case .text = s.kind { model.editing = .init(stamp: s, isNew: false) }
        case let (.links, .empty(p)):
            model.newLink = .init(x: p.x / max(pageSize.width, 1), y: p.y / max(pageSize.height, 1))
        default: break
        }
    }

    func apply(_ edit: AnnotationModel.TextEdit, text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = board.stamps.filter { $0.id != edit.stamp.id }
        if !clean.isEmpty {
            var s = edit.stamp
            s.kind = .text(clean)
            list.append(s)
        }
        commit(list, name: "Texte")
    }

    func recolorSelection(_ color: String) {
        guard let id = board.selection, let i = board.stamps.firstIndex(where: { $0.id == id }) else { return }
        var list = board.stamps
        list[i].color = color
        commit(list, name: "Couleur")
    }

    func deleteSelection() {
        guard let id = board.selection else { return }
        commit(board.stamps.filter { $0.id != id }, name: "Supprimer")
    }

    func duplicateSelection() {
        guard let s = board.stamps.first(where: { $0.id == board.selection }) else { return }
        var copy = s
        copy.id = UUID()
        copy.x = min(s.x + 18, pageSize.width)
        copy.y = min(s.y + 18, pageSize.height)
        commit(board.stamps + [copy], name: "Dupliquer")
        board.selection = copy.id
    }

    func copyPage() {
        flush()
        AnnotationModel.copied = desk.content(page: page.id, layer: model.layer)
    }

    /// Ajoute les annotations copiées à celles de la page, au même endroit.
    func pastePage() {
        guard let copied = AnnotationModel.copied else { return }
        if !copied.stamps.isEmpty { commit(board.stamps + copied.stamps.map { var s = $0; s.id = UUID(); return s }, name: "Coller") }
        if let ink = InkRenderer.drawing(copied.ink), !ink.strokes.isEmpty {
            let old = canvas.drawing
            history.registerUndo(withTarget: self) { target in target.canvas.drawing = old }
            canvas.drawing = old.appending(ink)
        }
        updateUndo()
    }

    func clearPage() {
        let empty = PKDrawing()
        let old = canvas.drawing
        commit([], name: "Tout effacer")
        history.registerUndo(withTarget: self) { target in target.canvas.drawing = old }
        canvas.drawing = empty
        updateUndo()
    }

    private func commit(_ list: [Stamp], name: String) {
        var content = desk.content(page: page.id, layer: model.layer)
        let old = content.stamps
        guard old != list else { board.stamps = list; return }
        content.stamps = list
        desk.save(content, page: page.id, layer: model.layer)
        board.stamps = list
        model.selection = list.first { $0.id == board.selection }
        history.registerUndo(withTarget: self) { target in target.commit(old, name: name) }
        history.setActionName(name)
        updateUndo()
    }

    // MARK: Annuler, rétablir

    private var manager: UndoManager? { model.tool == .pencil ? (canvas.undoManager ?? history) : history }

    func undo() { manager?.undo(); updateUndo() }
    func redo() { manager?.redo(); updateUndo() }

    private func updateUndo() {
        model.canUndo = manager?.canUndo ?? false
        model.canRedo = manager?.canRedo ?? false
    }

    // MARK: Renvois

    func rebuildLinks() {
        links.forEach { $0.removeFromSuperview() }
        links = []
        guard model.tool == .links, let score = reader.score else { return }
        links = score.links.filter { $0.page == page.id }.map { link in
            let mark = LinkMark(id: link.id, x: link.x, y: link.y, label: score.pageIndex(link.target).map { "\($0 + 1)" } ?? "?",
                                isReturn: (score.pageIndex(link.target) ?? 0) < (score.pageIndex(page.id) ?? 0))
            let v = LinkView(mark: mark)
            let button = UIButton(type: .custom)
            button.frame = v.bounds
            button.accessibilityLabel = v.accessibilityLabel
            button.showsMenuAsPrimaryAction = true
            button.menu = UIMenu(children: [
                UIAction(title: "Aller à la page \(mark.label)", image: UIImage(systemName: "arrow.right")) { [weak self] _ in
                    if let i = self?.reader.pages.firstIndex(where: { $0.id == link.target }) { self?.reader.annotate(pageAt: i) }
                },
                UIAction(title: "Supprimer le renvoi", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                    self?.reader.app.library.update(score.id) { $0.links.removeAll { $0.id == link.id } }
                    self?.rebuildLinks()
                },
            ])
            v.isAccessibilityElement = false
            v.addSubview(button)
            view.addSubview(v)
            return v
        }
        track()
    }
}
