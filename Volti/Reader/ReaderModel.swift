import Observation
import SwiftUI
import UIKit

/// Un morceau dans la file : une partition entière, ou le passage couvert par un signet.
struct QueueItem: Identifiable, Hashable {
    var id = UUID()
    var score: UUID?
    var bookmark: UUID?
    var note = ""
}

enum ReaderPanel: String, Identifiable {
    case display, pages, info, metronome, tuner, keyboard, audio, setlist, handsFree
    var id: String { rawValue }
}

/// L'état du lecteur : ce qui est ouvert, où l'on est, ce qu'on est en train de faire.
@MainActor @Observable
final class ReaderModel: Identifiable, StageDelegate {
    enum Mode: Equatable { case reading, annotating(page: Int) }
    enum Loading: Equatable { case ready, downloading, missing(String) }

    nonisolated let id = UUID()
    @ObservationIgnored let app: AppModel

    private(set) var items: [QueueItem]
    private(set) var itemIndex = 0
    let setlist: UUID?

    private(set) var loading: Loading = .ready
    private(set) var images: PageImages?
    private(set) var desk: InkDesk?
    private(set) var pages: [PageRef] = []
    private(set) var position = ReadingPosition(page: 0)
    private(set) var viewport = CGSize(width: 1024, height: 1366)
    private(set) var autoCrop: CropRect?
    /// Systèmes trouvés, page par page.
    private(set) var bands: [UUID: [SystemBand]] = [:]
    /// Page quittée par un renvoi, pour pouvoir y revenir.
    private(set) var returnPage: UUID?

    var isChromeVisible = true
    var mode: Mode = .reading
    var panel: ReaderPanel?
    var isLocked = false
    var autoScroll = false { didSet { rolling?.autoScroll = autoScroll ? app.preferences.value.scrollSpeed : 0 } }

    @ObservationIgnored private weak var stage: (any Stage)?
    @ObservationIgnored private weak var rolling: (any RollingStage)?
    @ObservationIgnored private var bandsTask: Task<Void, Never>?
    /// Dernière page demandée par le suivi : si l'on tourne à la main, il ne nous ramène pas de force.
    @ObservationIgnored private var followed: ReadingPosition?
    @ObservationIgnored private var lit: FollowMark?
    @ObservationIgnored private var lastComing: Int?
    @ObservationIgnored private var openedAt: Date?
    @ObservationIgnored private var cropTask: Task<Void, Never>?

    init(app: AppModel, items: [QueueItem], start: Int = 0, page: UUID? = nil, setlist: UUID? = nil) {
        self.app = app
        self.items = items
        self.setlist = setlist
        itemIndex = min(max(start, 0), max(items.count - 1, 0))
        openCurrent(at: page.map(StartPoint.page) ?? .resume, direction: 0)
    }

    // MARK: Ce qui est ouvert

    var item: QueueItem? { items.indices.contains(itemIndex) ? items[itemIndex] : nil }
    var score: Score? { item?.score.flatMap { app.library.scores[$0] } }
    var isSetlist: Bool { setlist != nil }

    var title: String {
        guard let item else { return "" }
        if item.score == nil { return item.note.isEmpty ? "Pause" : item.note }
        if let b = item.bookmark, let mark = score?.bookmarks.first(where: { $0.id == b }) { return mark.title }
        return score?.title ?? "Partition supprimée"
    }

    private enum StartPoint { case resume, beginning, end, page(UUID) }

    private func openCurrent(at start: StartPoint, direction: Int) {
        closeCurrent()
        returnPage = nil
        autoCrop = nil
        bands = [:]
        followed = nil
        lit = nil
        guard let item, let scoreID = item.score else {
            images = nil; desk = nil; pages = []; loading = .ready
            return
        }
        guard let score = app.library.scores[scoreID] else {
            images = nil; desk = nil; pages = []
            loading = .missing("Cette partition n'est plus dans ta bibliothèque.")
            return
        }
        guard app.library.isAvailable(score) else {
            images = nil; desk = nil; pages = []
            loading = .downloading
            download(score, start: start)
            return
        }
        guard let document = ScoreDocument(url: app.library.blobs.url(score.file)) else {
            images = nil; desk = nil; pages = []
            loading = .missing("Ce PDF est illisible ou protégé par un mot de passe.")
            return
        }
        app.library.update(scoreID) { $0.reconcilePages(pdfPageCount: document.pageCount) }
        images = PageImages(document: document)
        desk = InkDesk(score: scoreID, library: app.library)
        loading = .ready
        refreshPages()
        let resume = app.library.local[scoreID]?.position ?? ReadingPosition(page: 0)
        switch start {
        case .resume: position = isSetlist || item.bookmark != nil ? ReadingPosition(page: 0) : flow.normalized(resume)
        case .beginning: position = ReadingPosition(page: 0)
        case .end: position = flow.normalized(ReadingPosition(page: pages.count - 1))
        case let .page(id): position = flow.normalized(ReadingPosition(page: pages.firstIndex { $0.id == id } ?? 0))
        }
        openedAt = Date()
        app.library.markOpened(scoreID)
        if let beat = app.library.scores[scoreID]?.beat, !app.metronome.isRunning { app.metronome.beat = beat }
        computeCrop()
        findSystems()
        if let kit = score.kit { unpack(kit, of: scoreID) }
    }

    private func closeCurrent() {
        stage?.flush()
        cropTask?.cancel()
        bandsTask?.cancel()
        bankPractice()
        if app.player.score != nil, app.player.score == item?.score { app.player.unload() }
    }

    private func bankPractice() {
        if let openedAt, let id = item?.score { app.library.addPractice(Date().timeIntervalSince(openedAt), to: id) }
        openedAt = nil
    }

    /// Le son et le suivi envoyés depuis le PC arrivent après la partition.
    private func unpack(_ kit: FileRef, of score: UUID) {
        Task {
            try? await app.sync.fetch(kit)
            try? await Importer(library: app.library).openKit(of: score)
        }
    }

    func close() {
        closeCurrent()
        autoScroll = false
        app.library.saveLocalNow()
        app.endReading()
    }

    /// À appeler quand l'app passe en arrière-plan : rien ne doit rester en mémoire seulement.
    func persist() {
        stage?.flush()
        bankPractice()
        app.library.saveLocalNow()
    }

    /// De retour au premier plan : le temps de travail reprend, sans compter l'absence.
    func resume() { if openedAt == nil, item?.score != nil, images != nil { openedAt = Date() } }

    private func download(_ score: Score, start: StartPoint) {
        Task {
            do {
                try await app.sync.fetch(score.file)
                guard item?.score == score.id, loading == .downloading else { return }
                openCurrent(at: start, direction: 0)
            } catch {
                loading = .missing("Le fichier n'est pas encore sur cet appareil. \(error.localizedDescription)")
            }
        }
    }

    /// Après un changement de la fiche (pages réordonnées, renvoi ajouté, synchronisation…).
    func refreshPages() {
        guard let score else { pages = []; return }
        let previous = pages.indices.contains(position.page) ? pages[position.page].id : nil
        if let b = item?.bookmark, let mark = score.bookmarks.first(where: { $0.id == b }), let range = score.range(of: mark) {
            pages = Array(score.pages[range])
        } else {
            pages = score.pages
        }
        if let previous, let i = pages.firstIndex(where: { $0.id == previous }) { position.page = i }
        position = flow.normalized(position)
    }

    private func computeCrop() {
        guard let document = images?.document, let score else { return }
        let list = score.pages
        cropTask = Task { [weak self] in
            let found = await document.commonInkBounds(of: list)
            guard !Task.isCancelled else { return }
            self?.autoCrop = found
        }
    }

    /// Analyse les pages, en commençant par celle qu'on lit.
    private func findSystems() {
        guard let document = images?.document, pages.count <= 600 else { return }
        let here = position.page
        let order = pages.indices.sorted { abs($0 - here) < abs($1 - here) }.map { pages[$0] }
        bandsTask = Task { [weak self] in
            var found: [UUID: [SystemBand]] = [:]
            for (i, page) in order.enumerated() {
                found[page.id] = await document.systems(of: page)
                guard !Task.isCancelled else { return }
                // Les pages proches tout de suite, le reste d'un seul coup.
                if i == min(1, order.count - 1) || i == min(6, order.count - 1) || i == order.count - 1 { self?.bands = found }
            }
        }
    }

    // MARK: Mise en page

    var isLandscape: Bool { viewport.width > viewport.height }

    var layout: LayoutMode {
        let p = app.preferences.value
        return isLandscape ? p.landscape : p.portrait
    }

    var flow: PageFlow { PageFlow(count: pages.count, mode: layout, coverAlone: app.preferences.value.coverAlone) }

    func setLayout(_ mode: LayoutMode) {
        if isLandscape { app.preferences.value.landscape = mode } else { app.preferences.value.portrait = mode }
        if !mode.isRolling { autoScroll = false }
        position = flow.normalized(position)
    }

    func crop(for page: PageRef) -> CropRect? { page.crop ?? (app.preferences.value.autoCrop ? autoCrop : nil) }

    var stageState: StageState? {
        guard let images, let score, let desk else { return nil }
        let p = app.preferences.value
        let visible = score.layers.filter(\.isVisible).map(\.id)
        let revision = desk.revision &+ app.library.inkRevision &* 100_000
        let displays = pages.map { page in
            PageDisplay(page: page, size: images.document.size(of: page), crop: crop(for: page), paper: p.paper, layers: visible,
                        active: p.pencilWrites ? visible.last : nil,
                        links: p.showsLinks ? marks(on: page, of: score) : [], inkRevision: revision, bands: bands[page.id] ?? [])
        }
        return StageState(displays: displays, flow: flow, position: position, paper: p.paper, animate: p.animateTurns,
                          pencilWrites: p.pencilWrites, tapZone: p.tapZone, tool: p.tool, area: viewport)
    }

    private func marks(on page: PageRef, of score: Score) -> [LinkMark] {
        score.links.filter { $0.page == page.id }.map { link in
            let number = score.pageIndex(link.target).map { "\($0 + 1)" } ?? "?"
            return LinkMark(id: link.id, x: link.x, y: link.y, label: number, isReturn: (score.pageIndex(link.target) ?? 0) < (score.pageIndex(page.id) ?? 0))
        }
    }

    func attach(_ stage: any Stage) {
        self.stage = stage
        rolling = stage as? any RollingStage
        rolling?.onPage = { [weak self] in self?.scrolled(to: $0) }
        push(direction: 0)
        if lit != nil { stage.light(lit) }
    }

    /// Envoie l'état à l'écran sans attendre le prochain passage de SwiftUI.
    func push(direction: Int) {
        guard mode == .reading, let state = stageState else { return }
        stage?.apply(state, direction: direction)
    }

    // MARK: Tourner

    @discardableResult
    func turn(_ direction: Int) -> Bool {
        if direction == 0 { autoScroll = false; return false }
        if layout.isRolling, let rolling {
            if rolling.step(direction) { return true }
        } else if let next = direction > 0 ? flow.next(after: position) : flow.previous(before: position) {
            move(to: next, direction: direction)
            return true
        }
        if direction > 0, itemIndex + 1 < items.count { go(toItem: itemIndex + 1, at: .beginning, direction: 1); return true }
        if direction < 0, itemIndex > 0 { go(toItem: itemIndex - 1, at: .end, direction: -1); return true }
        return false
    }

    private func move(to p: ReadingPosition, direction: Int) {
        position = p
        if let id = item?.score, item?.bookmark == nil { app.library.remember(p, in: id) }
        app.player.noteTurn(to: pages.indices.contains(p.page) ? pages[p.page].id : nil)
        push(direction: direction)
    }

    private func scrolled(to page: Int) {
        position = ReadingPosition(page: page)
        if let id = item?.score, item?.bookmark == nil { app.library.remember(position, in: id) }
        app.player.noteTurn(to: pages.indices.contains(page) ? pages[page].id : nil)
    }

    func go(toPage index: Int) {
        guard pages.indices.contains(index) else { return }
        let p = flow.normalized(ReadingPosition(page: index))
        guard p != position else { return }
        move(to: p, direction: p.page > position.page || (p.page == position.page && p.half) ? 1 : -1)
    }

    func go(toPageID id: UUID) { if let i = pages.firstIndex(where: { $0.id == id }) { go(toPage: i) } }

    func go(toItem index: Int) { go(toItem: index, at: .beginning, direction: index > itemIndex ? 1 : -1) }

    private func go(toItem index: Int, at start: StartPoint, direction: Int) {
        guard items.indices.contains(index), index != itemIndex else { return }
        let old = itemIndex
        closeCurrent()
        itemIndex = index
        openCurrent(at: start, direction: direction)
        if old != index { UIAccessibility.post(notification: .announcement, argument: title) }
    }

    func openLink(_ id: UUID) {
        guard let score, let link = score.links.first(where: { $0.id == id }) else { return }
        returnPage = link.page
        go(toPageID: link.target)
    }

    func comeBack() {
        guard let page = returnPage else { return }
        returnPage = nil
        go(toPageID: page)
    }

    // MARK: Suivre la musique

    /// L'enregistrement calé sur les mesures, s'il y en a un.
    var timedTrack: AudioTrack? { score.flatMap { s in s.timing == nil ? nil : s.audio.first(where: \.isTimed) } }
    var isFollowing: Bool { timedTrack != nil && app.player.track?.id == timedTrack?.id && app.player.score == score?.id }

    func toggleFollow() {
        guard let score, let track = timedTrack else { return }
        if isFollowing { app.player.toggle(); return }
        guard app.library.blobs.contains(track.file) else {
            app.say("Le son de cette partition n'est pas encore sur cet appareil.")
            app.sync.syncNow()
            return
        }
        autoScroll = false
        app.player.load(track, score: score.id, url: app.library.blobs.url(track.file))
        followed = nil
        // On part de la page ouverte, pas forcément du début.
        if let timing = score.timing, pages.indices.contains(position.page), let source = pages[position.page].source, position.page > 0,
           let first = timing.boxes.firstIndex(where: { $0.page == source }), let t = timing.time(of: first, near: 0) { app.player.seek(to: t) }
        app.player.play()
        if let failure = app.player.failure { app.say(failure, tone: .problem) }
    }

    func stopFollow() {
        app.player.unload()
        lit = nil
        followed = nil
        stage?.light(nil)
    }

    /// Appelé par le lecteur audio : éclaire la mesure, et tourne juste avant d'en avoir besoin.
    func follow(_ time: Double) {
        guard mode == .reading, isFollowing, let timing = score?.timing, let now = timing.event(at: time) else { return }
        func index(_ event: Int) -> Int? { pages.firstIndex { $0.source == timing.boxes[timing.events[event].box].page && $0.rotation == 0 } }
        // La page suivante arrive un peu avant : au plus une demi-seconde, au plus un tiers de mesure.
        let span = timing.span(of: now), rate = max(app.player.rate, 0.1)
        let lead = min(0.5 * rate, (span.upperBound - span.lowerBound) * 0.34)
        let coming = app.player.isPlaying ? (timing.event(at: time + lead) ?? now) : now
        if coming != lastComing || followed == nil, let page = index(coming), !layout.isRolling {
            lastComing = coming
            let rect = timing.boxes[timing.events[coming].box].rect
            let target = place(for: rect, on: page)
            if target != followed {
                followed = target
                if target != position { move(to: target, direction: target.page > position.page || (target.page == position.page && target.half) ? 1 : -1) }
            }
        }
        guard let page = index(now) else { return }
        lit = FollowMark(page: pages[page].id, rect: timing.boxes[timing.events[now].box].rect, progress: timing.progress(at: time, in: now))
        stage?.light(lit)
    }

    /// Position qui montre cette mesure. En demi-page, la suite se découvre dès qu'on passe sous la coupure.
    private func place(for rect: CropRect, on page: Int) -> ReadingPosition {
        guard layout == .half, page + 1 < pages.count, let state = stageState else { return flow.normalized(ReadingPosition(page: page)) }
        let d = state.displays[page]
        let g = PageGeometry(page: .init(width: d.size.width, height: d.size.height), crop: d.crop, area: .init(width: viewport.width, height: viewport.height))
        let top = (viewport.height - g.visible.height) / 2 + g.pageOrigin.y
        let middle = (top + (rect.y + rect.height / 2) * g.fullSize.height) / max(viewport.height, 1)
        return ReadingPosition(page: page, half: middle > state.split(page))
    }

    func held(page: UUID, at p: CGPoint) {
        guard let timing = score?.timing, timedTrack != nil, let source = pages.first(where: { $0.id == page })?.source,
              let box = timing.box(page: source, x: p.x, y: p.y), let t = timing.time(of: box, near: app.player.time) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if !isFollowing { toggleFollow() }
        app.player.loop = nil
        app.player.seek(to: t)
        if !app.player.isPlaying { app.player.play() }
    }

    /// Répète la ligne en cours, ou reprend la lecture normale.
    func toggleLineLoop() {
        guard isFollowing, let timing = score?.timing else { return }
        if app.player.loop != nil { app.player.loop = nil; return }
        guard let now = timing.event(at: app.player.time) else { return }
        app.player.loop = timing.line(around: now)
    }

    // MARK: Événements de la scène

    func toggleChrome() {
        guard !isLocked else { return }
        withAnimation(.easeOut(duration: 0.2)) { isChromeVisible.toggle() }
    }

    func viewportChanged(_ size: CGSize) {
        guard size != viewport, size.width > 1, size.height > 1 else { return }
        Task { @MainActor in
            self.viewport = size
            self.position = self.flow.normalized(self.position)
        }
    }

    func keyPressed(_ code: Int) -> Bool {
        guard let action = app.preferences.value.pedal[code], action != .none else { return false }
        perform(action)
        return true
    }

    func perform(_ action: PedalAction) {
        switch action {
        case .none: break
        case .next: turn(1)
        case .previous: turn(-1)
        case .nextPiece: go(toItem: itemIndex + 1)
        case .previousPiece: go(toItem: itemIndex - 1)
        case .firstPage: go(toPage: 0)
        case .metronome: app.metronome.toggle()
        case .playPause: if timedTrack != nil, app.player.track == nil { toggleFollow() } else { app.player.toggle() }
        case .controls: toggleChrome()
        }
    }

    /// Deux tapes sur l'Apple Pencil : gomme, puis retour au crayon.
    func pencilDoubleTapped() {
        var tool = app.preferences.value.tool
        tool.kind = tool.kind == .eraser ? .pen : .eraser
        app.preferences.value.tool = tool
        push(direction: 0)
        app.say(tool.kind == .eraser ? "Gomme" : "Stylo")
    }

    func annotate(pageAt index: Int) {
        guard pages.indices.contains(index) else { return }
        stage?.flush()
        panel = nil
        withAnimation(.easeOut(duration: 0.2)) {
            isChromeVisible = true
            mode = .annotating(page: index)
        }
    }

    func stopAnnotating() {
        if case let .annotating(page) = mode {
            position = flow.normalized(ReadingPosition(page: page))
        }
        withAnimation(.easeOut(duration: 0.2)) { mode = .reading }
    }
}
