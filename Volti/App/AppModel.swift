import Observation
import SwiftUI
import UIKit

/// Le point de rencontre : la bibliothèque, les réglages, les outils, et ce qui est ouvert.
@MainActor @Observable
final class AppModel {
    let library: Library
    let preferences: PreferenceStore
    let sync: SyncController
    let metronome = Metronome()
    let tuner = Tuner()
    let tones = ToneGenerator()
    let player = TrackPlayer()
    let recorder = PracticeRecorder()
    let faces = FaceTurner()
    let midi = MIDIHub()
    let link = LinkHub()
    @ObservationIgnored private let spotlight = Spotlight()
    @ObservationIgnored private var desks = NSMapTable<NSString, InkDesk>.strongToWeakObjects()
    /// La fenêtre qui montre la bibliothèque et le lecteur principal.
    var principal: UUID?
    /// Celui qui répond aux raccourcis de Siri.
    private(set) static weak var current: AppModel?
    @ObservationIgnored let thumbnails: Thumbnails

    var reader: ReaderModel?
    private(set) var toast: Toast?
    /// Une invitation reçue par lien ou par code QR, à confirmer.
    var invitation: SyncAccount?

    @ObservationIgnored private var toastTimer: Task<Void, Never>?

    init(root: URL, defaults: UserDefaults = .standard) throws {
        library = try Library(root: root)
        preferences = PreferenceStore(defaults: defaults)
        sync = SyncController(library: library, defaults: defaults)
        thumbnails = Thumbnails(library: library)
        let p = preferences.value
        metronome.volume = p.clickVolume
        metronome.sound = p.clickSound
        library.onLocalChange = { [weak self] in
            guard let self else { return }
            sync.syncSoon()
            spotlight.refresh(library)
        }
        library.onFailure = { [weak self] in self?.say($0, tone: .problem) }
        sync.onChange = { [weak self] in self?.remoteChanged($0) }
        player.onTurn = { [weak self] in self?.reader?.go(toPageID: $0) }
        player.onTime = { [weak self] in self?.reader?.follow($0) }
        metronome.onPosition = { [weak self] in self?.reader?.guided(at: $0) }
        metronome.onStop = { [weak self] in self?.reader?.clearGuide() }
        midi.onMessage = { [weak self] in self?.received($0) }
        midi.channel = p.midiChannel
        link.onCue = { [weak self] in self?.follow($0) }
        link.onFile = { [weak self] in self?.receive($0, for: $1) }
        link.fileFor = { [weak self] id in
            guard let self, let score = reader?.score, score.id == id, library.isAvailable(score) else { return nil }
            return library.blobs.url(score.file)
        }
        if !p.midi.isEmpty || library.scores.values.contains(where: { $0.program != nil }) { midi.start() }
        for stamp in p.stamps { library.save(stamp) }
        if !p.stamps.isEmpty { preferences.value.stamps = [] }
        Self.current = self
        spotlight.refresh(library)
        faces.onTurn = { [weak self] in self?.reader?.turn($0 == .next ? 1 : -1) }
    }

    static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Volti", isDirectory: true)
    }

    // MARK: Lire

    func open(_ score: Score, page: UUID? = nil) {
        reader = ReaderModel(app: self, items: [QueueItem(score: score.id)], page: page)
        readingStarted()
    }

    func open(_ score: Score, bookmark: Bookmark) {
        reader = ReaderModel(app: self, items: [QueueItem(score: score.id, bookmark: bookmark.id)])
        readingStarted()
    }

    func play(_ list: Setlist, from index: Int = 0) {
        // Une partition à la corbeille garde sa place dans la liste, mais on ne la joue pas.
        let entries = list.entries.enumerated().filter { $0.element.score.map { library.trash[$0] == nil } ?? true }
        let items = entries.map { QueueItem(score: $0.element.score, bookmark: $0.element.bookmark, note: $0.element.note) }
        guard !items.isEmpty else { say("Cette setlist est vide."); return }
        let index = entries.firstIndex { $0.offset >= index } ?? 0
        reader = ReaderModel(app: self, items: items, start: index, setlist: list.id)
        readingStarted()
    }

    private func readingStarted() {
        UIApplication.shared.isIdleTimerDisabled = preferences.value.keepAwake
        applyFaceGesture()
    }

    func endReading() {
        reader = nil
        metronome.stop()
        tuner.stop()
        tones.silence()
        player.unload()
        faces.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func applyFaceGesture() {
        let p = preferences.value
        if reader != nil, p.face != .off { faces.start(p.face, sensitivity: p.faceSensitivity) } else { faces.stop() }
    }

    /// Deux fenêtres sur la même partition partagent les mêmes calques : aucun trait n'écrase l'autre.
    func desk(for score: UUID) -> InkDesk {
        let key = score.uuidString as NSString
        if let known = desks.object(forKey: key) { return known }
        let new = InkDesk(score: score, library: library)
        desks.setObject(new, forKey: key)
        return new
    }

    func open(spotlight id: String) {
        if let score = UUID(uuidString: id).flatMap({ library.scores[$0] }) { reader?.close(); open(score) }
    }

    // MARK: iPad reliés

    private func follow(_ cue: PageCue) {
        guard let score = library.scores[cue.score] ?? library.score(withFile: cue.hash) else { link.ask(for: cue); return }
        if reader?.score?.id != score.id {
            if case .annotating = reader?.mode { return }
            reader?.close()
            open(score)
        }
        reader?.show(cue)
    }

    /// Une partition reçue de l'iPad qui dirige. Son empreinte doit être celle annoncée.
    private func receive(_ file: URL, for cue: PageCue) {
        guard library.scores[cue.score] == nil, let ref = try? library.blobs.add(fileAt: file, ext: "pdf"), ref.hash == cue.hash,
              let document = ScoreDocument(url: library.blobs.url(ref)) else { say("La partition n'a pas pu être reçue.", tone: .problem); return }
        var score = Score(id: cue.score, title: String(cue.title.prefix(300)), composer: String(cue.composer.prefix(300)), file: ref)
        score.reconcilePages(pdfPageCount: document.pageCount)
        library.save(score)
        follow(cue)
    }

    // MARK: MIDI

    /// Une touche ou une pédale MIDI : l'action choisie, ou la partition qui porte ce numéro de programme.
    private func received(_ message: MIDIMessage) {
        if let action = preferences.value.midi[message.key], action != .none {
            if let reader { reader.perform(action) } else if action == .metronome { metronome.toggle() }
        } else if case let .program(n) = message, reader?.score?.program != n + 1,
                  let score = library.scores.values.filter({ $0.program == n + 1 }).min(by: { $0.title.sortKey < $1.title.sortKey }) {
            reader?.close()
            open(score)
        }
    }

    // MARK: Importer

    func add(_ urls: [URL], toSetlist list: UUID? = nil) async {
        guard !urls.isEmpty else { return }
        let summary = await Importer(library: library).add(urls)
        if let list { library.add(summary.added, toSetlist: list) }
        say(summary.message, tone: summary.problems.isEmpty ? .success : .problem)
    }

    /// Les PDF posés dans le dossier de Volti (câble USB, app Fichiers) sont rangés à l'ouverture.
    func collectInbox() async {
        let fm = FileManager.default
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let known: Set<String> = ["volti", "pdf", "jpg", "jpeg", "png", "heic"]
        var files: [URL] = []
        for folder in [documents, documents.appendingPathComponent("Inbox")] {
            files += ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { known.contains($0.pathExtension.lowercased()) }
        }
        guard !files.isEmpty else { return }
        let importer = Importer(library: library)
        var summary = ImportSummary()
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            do {
                switch try await importer.take(file) {
                case let .added(id): summary.added.append(id)
                case let .updated(id): summary.updated.append(id)
                case .known: break
                }
                try? fm.removeItem(at: file)
            } catch {
                // On laisse le fichier en place : il n'est pas perdu.
                summary.problems.append(error.localizedDescription)
            }
        }
        if !summary.added.isEmpty || !summary.updated.isEmpty || !summary.problems.isEmpty { say(summary.message, tone: summary.problems.isEmpty ? .success : .problem) }
    }

    func addExamples() async {
        let urls = ["Exemple - Prélude en do majeur", "Exemple - Menuet en sol majeur", "Exemple - Hymne à la joie"].compactMap {
            Bundle.main.url(forResource: $0, withExtension: "volti") ?? Bundle.main.url(forResource: $0, withExtension: "pdf")
        }
        let details: [String: (String, String, String, Beat, [String])] = [
            "Exemple - Prélude en do majeur": ("Prélude en do majeur, BWV 846", "Johann Sebastian Bach", "Do majeur", Beat(bpm: 72, beatsPerBar: 4), ["piano"]),
            "Exemple - Menuet en sol majeur": ("Menuet en sol majeur, BWV Anh. 114", "Christian Petzold", "Sol majeur", Beat(bpm: 116, beatsPerBar: 3), ["piano"]),
            "Exemple - Hymne à la joie": ("Hymne à la joie", "Ludwig van Beethoven", "Ré majeur", Beat(bpm: 108, beatsPerBar: 4), ["débutant"]),
        ]
        let importer = Importer(library: library)
        var count = 0
        for url in urls {
            guard let id = try? await importer.add(url), let d = details[url.deletingPathExtension().lastPathComponent] else { continue }
            library.update(id) {
                $0.title = d.0; $0.composer = d.1; $0.key = d.2; $0.beat = d.3; $0.tags = d.4; $0.genre = "Classique"
            }
            count += 1
        }
        if count == 0 { say("Les exemples sont déjà dans ta bibliothèque.") }
    }

    // MARK: Liens entrants

    func open(url: URL) {
        if url.isFileURL {
            Task { await add([url]) }
        } else if let account = SyncAccount(pairing: url) {
            if account != sync.account { invitation = account } else { say("Cet appareil est déjà relié à cette bibliothèque.") }
        }
    }

    private func remoteChanged(_ ids: [String]) {
        guard let reader, let score = reader.item?.score else { return }
        if ids.contains(RecordID.score(score)) { reader.refreshPages() }
        if ids.contains(where: { $0.hasPrefix(RecordID.inkPrefix(score: score)) }) { reader.desk?.forget() }
        reader.push(direction: 0)
    }

    // MARK: Messages

    func say(_ text: String, tone: Toast.Tone = .info) {
        toastTimer?.cancel()
        withAnimation(.spring(duration: 0.35, bounce: 0.15)) { toast = Toast(text: text, tone: tone) }
        UIAccessibility.post(notification: .announcement, argument: text)
        toastTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(tone == .problem ? 6 : 2.6))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) { self?.toast = nil }
        }
    }
}
