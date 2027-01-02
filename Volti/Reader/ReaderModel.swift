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
    case display, pages, info, metronome, tuner, keyboard, audio, setlist, handsFree, link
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
    /// Le lecteur principal : lui seul commande le métronome, le son et les autres iPad.
    let isMain: Bool
    @ObservationIgnored var onClose: () -> Void = {}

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
    var isPickingTab = false
    var autoScroll = false { didSet { rolling?.autoScroll = autoScroll ? app.preferences.value.scrollSpeed : 0 } }

    /// Suivi au métronome en cours, et temps restants avant de jouer.
    private(set) var guide: TempoGuide?
    private(set) var guideCount: Int?
    @ObservationIgnored private var guideStep = 0
    @ObservationIgnored private var guideMeter = 4

    @ObservationIgnored private weak var stage: (any Stage)?
    @ObservationIgnored private weak var rolling: (any RollingStage)?
    @ObservationIgnored private var bandsTask: Task<Void, Never>?
    /// Dernière page demandée par le suivi : si l'on tourne à la main, il ne nous ramène pas de force.
    @ObservationIgnored private var followed: ReadingPosition?
    @ObservationIgnored private var lit: FollowMark?
    @ObservationIgnored private var lastComing: Int?
    @ObservationIgnored private var openedAt: Date?
    @ObservationIgnored private var cropTask: Task<Void, Never>?

    init(app: AppModel, items: [QueueItem], start: Int = 0, page: UUID? = nil, setlist: UUID? = nil, isMain: Bool = true) {
        self.app = app
        self.items = items
        self.setlist = setlist
        self.isMain = isMain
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
        guide = nil
        guideCount = nil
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
        guard let document = ScoreDocument(url: app.library.blobs.url(score.file), clean: score.clean) else {
            images = nil; desk = nil; pages = []
            loading = .missing("Ce PDF est illisible ou protégé par un mot de passe.")
            return
        }
        app.library.update(scoreID) { $0.reconcilePages(pdfPageCount: document.pageCount) }
        images = PageImages(document: document)
        desk = app.desk(for: scoreID)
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
        if isMain { app.midi.announce(score.program) }
        broadcast()
        if isMain, let beat = app.library.scores[scoreID]?.beat, !app.metronome.isRunning { app.metronome.beat = beat }
        computeCrop()
        findSystems()
        if let kit = score.kit { unpack(kit, of: scoreID) }
    }

    private func closeCurrent() {
        stage?.flush()
        cropTask?.cancel()
        bandsTask?.cancel()
        bankPractice()
        if guide != nil { stopGuide() }
        if isMain, app.player.score != nil, app.player.score == item?.score { app.player.unload() }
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
        if isMain { app.endReading() }
        onClose()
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

    /// Analyse les pages, toujours la plus proche de celle qu'on lit, et garde le résultat pour la prochaine fois.
    private func findSystems() {
        guard let document = images?.document else { return }
        let all = pages, url = document.url, clean = document.clean, notebook = Analyses(pdf: url, clean: clean)
        // Un gros recueil ne se lit pas d'un bout à l'autre : on épargne la batterie.
        let reach = all.count <= 60 ? all.count : 24
        bandsTask = Task { @MainActor [weak self] in
            // Son propre document : l'analyse ne doit jamais faire attendre le dessin d'une page.
            let (known, own) = await Task.detached(priority: .utility) { (notebook.load(), ScoreDocument(url: url, clean: clean)) }.value
            guard let own, !Task.isCancelled else { return }
            var saved = known, found: [UUID: [SystemBand]] = [:], left = Set<Int>(), fresh = 0, unsaved = 0
            for (i, page) in all.enumerated() {
                if let key = Analyses.key(page) { if let lines = known[key] { found[page.id] = lines } else { left.insert(i) } } else { found[page.id] = [] }
            }
            @MainActor func show() { self?.bands = found; self?.growGuide(); fresh = 0 }
            @MainActor func keep() async {
                guard unsaved > 0 else { return }
                unsaved = 0
                let copy = saved
                await Task.detached(priority: .utility) { notebook.save(copy) }.value
            }
            if !found.isEmpty { show() }
            while !left.isEmpty {
                guard let here = self?.position.page else { return }
                guard let next = Analyses.next(among: left, near: here, reach: reach) else {
                    if fresh > 0 { show() }
                    await keep()
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    continue
                }
                let page = all[next], lines = await own.systems(of: page)
                guard !Task.isCancelled else { return }
                left.remove(next)
                found[page.id] = lines
                if let key = Analyses.key(page) { saved[key] = lines }
                fresh += 1
                unsaved += 1
                // La page ouverte et la suivante tout de suite, le reste par paquets.
                if abs(next - here) <= 1 || fresh >= 12 { show() }
                if unsaved >= 40 { await keep() }
            }
            if fresh > 0 { show() }
            await keep()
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
        } else if var next = direction > 0 ? flow.next(after: position) : flow.previous(before: position) {
            // Deux iPad en livre ouvert : l'autre montre déjà la page suivante, on avance donc de deux.
            if isMain, app.link.role == .leading, app.link.isSpread, layout == .single { next = (direction > 0 ? flow.next(after: next) : flow.previous(before: next)) ?? next }
            move(to: next, direction: direction)
            return true
        }
        // Des onglets ne s'enchaînent pas : seule une setlist passe au morceau suivant.
        guard isSetlist else { return false }
        if direction > 0, itemIndex + 1 < items.count { go(toItem: itemIndex + 1, at: .beginning, direction: 1); return true }
        if direction < 0, itemIndex > 0 { go(toItem: itemIndex - 1, at: .end, direction: -1); return true }
        return false
    }

    private func move(to p: ReadingPosition, direction: Int) {
        position = p
        if let id = item?.score, item?.bookmark == nil { app.library.remember(p, in: id) }
        app.player.noteTurn(to: pages.indices.contains(p.page) ? pages[p.page].id : nil)
        push(direction: direction)
        broadcast()
    }

    private func scrolled(to page: Int) {
        position = ReadingPosition(page: page)
        if let id = item?.score, item?.bookmark == nil { app.library.remember(position, in: id) }
        app.player.noteTurn(to: pages.indices.contains(page) ? pages[page].id : nil)
        broadcast()
    }

    func go(toPage index: Int) {
        guard pages.indices.contains(index) else { return }
        let p = flow.normalized(ReadingPosition(page: index))
        guard p != position else { return }
        move(to: p, direction: p.page > position.page || (p.page == position.page && p.half) ? 1 : -1)
    }

    func go(toPageID id: UUID) { if let i = pages.firstIndex(where: { $0.id == id }) { go(toPage: i) } }

    func go(toItem index: Int) { go(toItem: index, at: isSetlist ? .beginning : .resume, direction: index > itemIndex ? 1 : -1) }

    private func go(toItem index: Int, at start: StartPoint, direction: Int) {
        guard items.indices.contains(index), index != itemIndex else { return }
        let old = itemIndex
        closeCurrent()
        itemIndex = index
        openCurrent(at: start, direction: direction)
        if old != index { UIAccessibility.post(notification: .announcement, argument: title) }
    }

    // MARK: Onglets

    var hasTabs: Bool { !isSetlist && items.count > 1 }

    /// Ouvre d'autres partitions à côté de celle-ci : on passe de l'une à l'autre en gardant la page.
    func addTabs(_ scores: [UUID]) {
        guard !isSetlist, !scores.isEmpty else { return }
        let first = items.count
        items.append(contentsOf: scores.map { QueueItem(score: $0) })
        go(toItem: first)
    }

    func closeTab(_ index: Int) {
        guard hasTabs, items.indices.contains(index) else { return }
        if index == itemIndex { go(toItem: index == 0 ? 1 : index - 1) }
        items.remove(at: index)
        if index < itemIndex { itemIndex -= 1 }
    }

    // MARK: iPad reliés

    /// Annonce la page affichée aux iPad qui suivent.
    func broadcast() {
        guard isMain, app.link.role == .leading, let score, pages.indices.contains(position.page) else { return }
        let page = pages[position.page]
        app.link.announce(PageCue(score: score.id, hash: score.file.hash, title: score.title, composer: score.composer, page: page.id, source: page.source,
                                  index: score.pageIndex(page.id) ?? position.page, half: position.half))
    }

    /// Va à la page annoncée par l'iPad qui dirige.
    func show(_ cue: PageCue) {
        guard mode == .reading, let target = cue.target(in: pages) else { return }
        let p = flow.normalized(target)
        if p != position { move(to: p, direction: p.page >= position.page ? 1 : -1) }
    }

    // MARK: Nettoyer le scan

    func setClean(_ level: Int) {
        guard let id = score?.id, score?.clean != level else { return }
        stage?.flush()
        app.library.update(id) { $0.clean = level }
        guard let document = ScoreDocument(url: app.library.blobs.url(score?.file ?? FileRef(hash: "", ext: "", size: 0)), clean: level) else { return }
        images = PageImages(document: document)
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
        guard let score, let track = timedTrack else { toggleGuide(); return }
        if guide != nil { stopGuide() }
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
        guard mode == .reading, guide == nil, isFollowing, let timing = score?.timing, let now = timing.event(at: time) else { return }
        func index(_ event: Int) -> Int? { pages.firstIndex { $0.source == timing.boxes[timing.events[event].box].page && $0.rotation == 0 } }
        // La page suivante arrive un peu avant : au plus une demi-seconde, au plus un tiers de mesure.
        let span = timing.span(of: now), rate = max(app.player.rate, 0.1)
        let lead = min(0.5 * rate, (span.upperBound - span.lowerBound) * 0.34)
        let coming = app.player.isPlaying ? (timing.event(at: time + lead) ?? now) : now
        if let page = index(coming) { prepare(coming, rect: timing.boxes[timing.events[coming].box].rect, on: page) }
        guard let page = index(now) else { return }
        lit = FollowMark(page: pages[page].id, rect: timing.boxes[timing.events[now].box].rect, progress: timing.progress(at: time, in: now))
        stage?.light(lit)
    }

    /// Amène à l'écran la mesure qui arrive. Une fois par mesure : si l'on tourne à la main, on n'est pas ramené de force.
    private func prepare(_ measure: Int, rect: CropRect, on page: Int) {
        guard measure != lastComing || followed == nil, !layout.isRolling else { return }
        lastComing = measure
        let target = place(for: rect, on: page)
        guard target != followed else { return }
        followed = target
        if target != position { move(to: target, direction: target.page > position.page || (target.page == position.page && target.half) ? 1 : -1) }
    }

    // MARK: Suivre au métronome

    /// Mesures trouvées sur une page, ou corrigées à la main.
    func measureCount(on page: PageRef) -> Int { TempoGuide.measures(in: bands[page.id] ?? [], count: score?.bars[page.id.uuidString]).count }

    func setMeasureCount(_ count: Int?, on page: PageRef) {
        guard let id = score?.id else { return }
        app.library.update(id) { $0.bars[page.id.uuidString] = count }
        growGuide()
    }

    private func guideSteps() -> [TempoGuide.Step] {
        guard let score else { return [] }
        let beats = app.metronome.beat.beatsPerBar
        if let timing = score.timing {
            let steps = TempoGuide.steps(from: timing, beatsPerBar: beats) { source in pages.first { $0.source == source && $0.rotation == 0 }?.id }
            if !steps.isEmpty { return steps }
        }
        var steps: [TempoGuide.Step] = [], signs = TempoGuide.Signs()
        for page in pages {
            let lines = bands[page.id] ?? [], count = score.bars[page.id.uuidString]
            signs.add(TempoGuide.signs(in: lines, count: count), past: steps.count)
            steps += TempoGuide.measures(in: lines, count: count).map { .init(page: page.id, rect: $0, beats: Double(beats)) }
        }
        guard app.preferences.value.playRepeats else { return steps }
        return TempoGuide.order(count: steps.count, signs: signs).map { steps[$0] }
    }

    /// Reprises trouvées dans le PDF.
    var repeatCount: Int { pages.reduce(0) { $0 + TempoGuide.signs(in: bands[$1.id] ?? [], count: score?.bars[$1.id.uuidString]).closes.count } }

    func toggleGuide() { if guide == nil { startGuide() } else { stopGuide() } }

    /// Lance le métronome et suit la partition mesure par mesure, à partir de la page ouverte.
    func startGuide() {
        guard isMain, mode == .reading, pages.indices.contains(position.page) else { return }
        let steps = guideSteps(), here = position.page
        let order = Dictionary(pages.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard let first = here == 0 ? steps.indices.first : steps.firstIndex(where: { (order[$0.page] ?? 0) >= here }) else {
            app.say(bands.count < pages.count ? "Volti analyse encore les pages : réessaie dans un instant." : "Aucune portée reconnue sur ces pages.")
            return
        }
        if app.player.track != nil { stopFollow() }
        autoScroll = false
        let countIn = Double(app.preferences.value.countIn * app.metronome.beat.beatsPerBar)
        app.metronome.stop()
        guide = TempoGuide(steps: steps, first: first, countIn: countIn)
        guideStep = first
        guideMeter = app.metronome.beat.beatsPerBar
        followed = nil
        lastComing = nil
        app.metronome.start()
        guard app.metronome.isRunning else { guide = nil; app.say("Le son est occupé par une autre app.", tone: .problem); return }
        app.metronome.silentFrom = app.preferences.value.clicksWhileGuiding ? nil : countIn
    }

    func stopGuide() {
        app.metronome.stop()
        clearGuide()
    }

    /// Le métronome s'est arrêté, quelle qu'en soit la raison.
    func clearGuide() {
        guard guide != nil else { return }
        guide = nil
        guideCount = nil
        lit = nil
        followed = nil
        stage?.light(nil)
    }

    /// Les pages d'un gros recueil finissent d'être analysées, ou l'on a corrigé un compte.
    func growGuide() {
        guard let guide else { return }
        let steps = guideSteps()
        if let more = guide.moved(to: steps) { self.guide = more } else if let same = steps.firstIndex(where: { $0.page == guide.steps[guideStep].page }) {
            var fresh = TempoGuide(steps: steps, first: same, countIn: 0)
            fresh?.jump(to: same, at: app.metronome.position, beatsPerBar: app.metronome.beat.beatsPerBar)
            self.guide = fresh
        }
    }

    /// Nouveau nombre de temps par mesure : on repart au début de la mesure en cours.
    private func changeMeter() {
        guideMeter = app.metronome.beat.beatsPerBar
        var fresh = TempoGuide(steps: guideSteps(), first: guideStep, countIn: 0)
        fresh?.jump(to: guideStep, at: app.metronome.position.rounded(.up), beatsPerBar: 1)
        guide = fresh
        if fresh == nil { stopGuide() }
    }

    /// Appelé par le métronome, une centaine de fois par seconde.
    func guided(at beat: Double) {
        if guide != nil, guideMeter != app.metronome.beat.beatsPerBar { changeMeter() }
        guard mode == .reading, let guide else { return }
        func show(_ i: Int, _ progress: Double) {
            let step = guide.steps[i]
            lit = FollowMark(page: step.page, rect: step.rect, progress: progress)
            stage?.light(lit)
        }
        func index(_ i: Int) -> Int? { pages.firstIndex { $0.id == guide.steps[i].page } }
        // La page suivante arrive un peu avant : au plus une demi-seconde, au plus un tiers de mesure.
        let bar = Double(app.metronome.beat.beatsPerBar), lead = min(0.5 * app.metronome.beat.bpm / 60, bar * 0.34)
        if case let .playing(next, _) = guide.moment(at: beat + lead), let page = index(next) { prepare(next, rect: guide.steps[next].rect, on: page) }
        switch guide.moment(at: beat) {
        case let .counting(left):
            if guideCount != left { guideCount = left }
            if let page = index(guide.first) { prepare(guide.first, rect: guide.steps[guide.first].rect, on: page) }
            show(guide.first, 0)
        case let .playing(step, progress):
            if guideCount != nil { guideCount = nil }
            guideStep = step
            show(step, progress)
        case .done:
            stopGuide()
        }
    }

    var isLooping: Bool { guide?.loop != nil }

    func toggleGuideLoop() { guide?.toggleLoop(around: guideStep, at: app.metronome.position) }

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
        guard !isLocked else { return }
        if let guide {
            // Pendant le suivi au métronome : reprendre à la mesure touchée, sur le prochain premier temps.
            // La ligne la plus proche du doigt, puis, dans une reprise, le passage le plus proche de l'instant présent.
            func distance(_ i: Int) -> Double { abs(guide.steps[i].rect.y + guide.steps[i].rect.height / 2 - p.y) * 10_000 + Double(abs(i - guideStep)) * 0.01 }
            guard let i = guide.steps.indices.filter({ guide.steps[$0].page == page && guide.steps[$0].rect.x <= p.x && p.x <= guide.steps[$0].rect.x + guide.steps[$0].rect.width })
                .min(by: { distance($0) < distance($1) }) else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self.guide?.jump(to: i, at: app.metronome.position, beatsPerBar: app.metronome.beat.beatsPerBar)
            followed = nil
            return
        }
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
        case .metronome: if guide != nil { stopGuide() } else { app.metronome.toggle() }
        case .guide: toggleGuide()
        case .playPause: if timedTrack != nil, app.player.track == nil { toggleFollow() } else { app.player.toggle() }
        case .controls: toggleChrome()
        }
    }

    /// Pression sur l'Apple Pencil Pro : annoter la page.
    func pencilSqueezed() { if mode == .reading, !isLocked { annotate(pageAt: position.page) } }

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
        if guide != nil { stopGuide() }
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
