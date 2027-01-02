import Foundation
import Observation

/// Ce qui ne concerne que cet appareil : où l'on en est, quand on a joué, combien de temps.
struct LocalScoreState: Codable, Equatable, Sendable {
    var position = ReadingPosition(page: 0)
    var openedAt: Date?
    /// Temps de travail par jour (« 2026-12-22 » → secondes).
    var practice: [String: Double] = [:]
}

/// La bibliothèque, telle que l'interface la voit. Chaque changement est écrit tout de suite sur le disque.
@MainActor @Observable
final class Library {
    private(set) var scores: [UUID: Score] = [:]
    /// Supprimées depuis moins de trente jours : encore récupérables, annotations comprises.
    private(set) var trash: [UUID: Score] = [:]
    private(set) var setlists: [UUID: Setlist] = [:]
    /// Les tampons dessinés par le musicien, les mêmes sur tous ses iPad.
    private(set) var stamps: [UUID: CustomStamp] = [:]
    private(set) var local: [UUID: LocalScoreState] = [:]
    /// Change quand l'encre d'une page est modifiée par la synchronisation.
    private(set) var inkRevision = 0

    @ObservationIgnored let paths: LibraryPaths
    @ObservationIgnored let store: RecordStore
    @ObservationIgnored let blobs: BlobStore
    @ObservationIgnored var onLocalChange: () -> Void = {}
    @ObservationIgnored var onFailure: (String) -> Void = { _ in }
    @ObservationIgnored private var localSave: Task<Void, Never>?

    init(root: URL) throws {
        paths = LibraryPaths(root: root)
        store = try RecordStore(paths: paths)
        blobs = BlobStore(directory: paths.blobs)
        if let data = try? Data(contentsOf: paths.localState),
           let saved = try? JSONDecoder.volti.decode([UUID: LocalScoreState].self, from: data) {
            local = saved
        }
        loadAll()
    }

    private func loadAll() {
        let decoder = JSONDecoder.volti
        var loaded: [UUID: Score] = [:]
        for id in store.ids(prefix: "score/") {
            if let data = store.read(id), let s = try? decoder.decode(Score.self, from: data) { loaded[s.id] = s }
        }
        scores = loaded.filter { $0.value.deletedAt == nil }
        trash = loaded.filter { $0.value.deletedAt != nil }
        var lists: [UUID: Setlist] = [:]
        for id in store.ids(prefix: "setlist/") {
            if let data = store.read(id), let s = try? decoder.decode(Setlist.self, from: data) { lists[s.id] = s }
        }
        setlists = lists
        var drawn: [UUID: CustomStamp] = [:]
        for id in store.ids(prefix: "stamp/") {
            if let data = store.read(id), let s = try? decoder.decode(CustomStamp.self, from: data) { drawn[s.id] = s }
        }
        stamps = drawn
    }

    // MARK: Partitions

    func save(_ score: Score) {
        guard scores[score.id] != score else { return }
        trash[score.id] = nil
        scores[score.id] = score
        write(RecordID.score(score.id), score)
    }

    func update(_ id: UUID, _ change: (inout Score) -> Void) {
        guard var s = scores[id] else { return }
        change(&s)
        save(s)
    }

    /// Met à la corbeille. Rien n'est perdu : la partition garde aussi sa place dans les setlists.
    func delete(scores ids: Set<UUID>) {
        for id in ids {
            guard var s = scores[id] else { continue }
            s.deletedAt = Date().storable
            scores[id] = nil
            trash[id] = s
            write(RecordID.score(id), s)
        }
    }

    func restore(_ ids: Set<UUID>) {
        for id in ids {
            guard var s = trash[id] else { continue }
            s.deletedAt = nil
            save(s)
        }
    }

    static let trashDays = 30

    /// Efface pour de bon ce qui attend depuis trente jours.
    func emptyOldTrash(now: Date = Date()) {
        let old = trash.values.filter { now.timeIntervalSince($0.deletedAt ?? now) > Double(Self.trashDays) * 86_400 }
        if !old.isEmpty { erase(Set(old.map(\.id))) }
    }

    /// Efface pour toujours, ici et sur les autres appareils.
    func erase(_ ids: Set<UUID>) {
        for id in ids {
            scores[id] = nil
            trash[id] = nil
            local[id] = nil
            remove(RecordID.score(id))
            for ink in store.ids(prefix: RecordID.inkPrefix(score: id)) { remove(ink) }
        }
        for var list in setlists.values where list.entries.contains(where: { $0.score.map(ids.contains) ?? false }) {
            list.entries.removeAll { $0.score.map(ids.contains) ?? false }
            save(list)
        }
        saveLocalSoon()
        purgeUnusedFiles()
    }

    /// Copie complète, annotations comprises.
    @discardableResult
    func duplicate(_ id: UUID) -> Score? {
        guard let original = scores[id] else { return nil }
        var copy = Score(title: original.title + " (copie)", composer: original.composer, file: original.file)
        copy.genre = original.genre
        copy.tags = original.tags
        copy.key = original.key
        copy.rating = original.rating
        copy.difficulty = original.difficulty
        copy.notes = original.notes
        copy.sourceCount = original.sourceCount
        copy.pages = original.pages
        copy.bookmarks = original.bookmarks
        copy.links = original.links
        copy.layers = original.layers
        copy.audio = original.audio
        copy.beat = original.beat
        copy.duration = original.duration
        copy.timing = original.timing
        copy.kit = original.kit
        copy.bars = original.bars
        for page in copy.pages {
            for layer in copy.layers {
                if let data = store.read(RecordID.ink(score: id, page: page.id, layer: layer.id)) {
                    try? store.write(RecordID.ink(score: copy.id, page: page.id, layer: layer.id), data)
                }
            }
        }
        save(copy)
        return copy
    }

    func score(withFile hash: String) -> Score? { scores.values.first { $0.file.hash == hash } }

    func isAvailable(_ score: Score) -> Bool { blobs.contains(score.file) }

    // MARK: Tampons

    var sortedStamps: [CustomStamp] {
        stamps.values.sorted { ($0.addedAt ?? .distantPast, $0.id.uuidString) < ($1.addedAt ?? .distantPast, $1.id.uuidString) }
    }

    func save(_ stamp: CustomStamp) {
        var s = stamp
        s.addedAt = s.addedAt ?? Date().storable
        guard stamps[s.id] != s else { return }
        stamps[s.id] = s
        write(RecordID.stamp(s.id), s)
    }

    func delete(stamp id: UUID) {
        stamps[id] = nil
        remove(RecordID.stamp(id))
    }

    // MARK: Setlists

    func save(_ list: Setlist) {
        guard setlists[list.id] != list else { return }
        setlists[list.id] = list
        write(RecordID.setlist(list.id), list)
    }

    func update(setlist id: UUID, _ change: (inout Setlist) -> Void) {
        guard var s = setlists[id] else { return }
        change(&s)
        save(s)
    }

    func delete(setlist id: UUID) {
        setlists[id] = nil
        remove(RecordID.setlist(id))
    }

    func add(_ ids: [UUID], toSetlist id: UUID) {
        update(setlist: id) { list in list.entries.append(contentsOf: ids.map { SetlistEntry(score: $0) }) }
    }

    var sortedSetlists: [Setlist] {
        setlists.values.sorted { a, b in
            switch (a.date, b.date) {
            case let (x?, y?) where x != y: x > y
            case (_?, nil): true
            case (nil, _?): false
            default: a.title.sortKey < b.title.sortKey
            }
        }
    }

    // MARK: Encre et symboles

    func layerContent(score: UUID, page: UUID, layer: UUID) -> LayerContent {
        guard let data = store.read(RecordID.ink(score: score, page: page, layer: layer)),
              let content = try? JSONDecoder.volti.decode(LayerContent.self, from: data) else { return LayerContent() }
        return content
    }

    func save(_ content: LayerContent, score: UUID, page: UUID, layer: UUID) {
        let id = RecordID.ink(score: score, page: page, layer: layer)
        if content.isEmpty { remove(id) } else { write(id, content) }
    }

    func hasAnnotations(_ score: UUID) -> Bool { !store.ids(prefix: RecordID.inkPrefix(score: score)).isEmpty }

    // MARK: État de cet appareil

    func remember(_ position: ReadingPosition, in score: UUID) {
        local[score, default: LocalScoreState()].position = position
        saveLocalSoon()
    }

    func markOpened(_ score: UUID) {
        local[score, default: LocalScoreState()].openedAt = Date()
        saveLocalSoon()
    }

    func addPractice(_ seconds: Double, to score: UUID, on date: Date = Date()) {
        guard seconds >= 5 else { return }
        local[score, default: LocalScoreState()].practice[Self.day(date), default: 0] += seconds
        saveLocalSoon()
    }

    func practice(days: Int) -> PracticeSummary {
        PracticeSummary(practice: local.mapValues(\.practice).filter { scores[$0.key] != nil }, today: Date(), length: days)
    }

    static func day(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func saveLocalSoon() {
        localSave?.cancel()
        localSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveLocalNow()
        }
    }

    func saveLocalNow() {
        if let data = try? JSONEncoder.volti.encode(local) { try? data.write(to: paths.localState, options: .atomic) }
    }

    // MARK: Recherche

    var composers: [Facet] { facets { $0.composer.isEmpty ? [] : [$0.composer] } }
    var genres: [Facet] { facets { $0.genre.isEmpty ? [] : [$0.genre] } }
    var tags: [Facet] { facets(\.tags) }

    struct Facet: Identifiable, Hashable { var name: String; var count: Int; var id: String { name } }

    private func facets(_ values: (Score) -> [String]) -> [Facet] {
        var counts: [String: Int] = [:]
        for s in scores.values { for v in values(s) { counts[v, default: 0] += 1 } }
        return counts.map { Facet(name: $0.key, count: $0.value) }.sorted { $0.name.sortKey < $1.name.sortKey }
    }

    func find(_ filter: LibraryFilter, text: String, sort: LibrarySort) -> [Score] {
        let words = text.searchable.split(separator: " ").map(String.init)
        let kept = scores.values.filter { s in
            guard filter.accepts(s, local: local[s.id]) else { return false }
            guard !words.isEmpty else { return true }
            let haystack = ([s.title, s.composer, s.genre, s.key, s.notes] + s.tags + s.bookmarks.map(\.title)).joined(separator: " ").searchable
            return words.allSatisfy(haystack.contains)
        }
        let effective: LibrarySort = filter == .recent ? .opened : sort
        return kept.sorted { a, b in
            switch effective {
            case .title: break
            case .composer:
                let x = a.composer.sortKey, y = b.composer.sortKey
                if x != y { return x.isEmpty ? false : (y.isEmpty ? true : x < y) }
            case .added: if a.addedAt != b.addedAt { return a.addedAt > b.addedAt }
            case .opened:
                let x = local[a.id]?.openedAt ?? .distantPast, y = local[b.id]?.openedAt ?? .distantPast
                if x != y { return x > y }
            case .rating: if a.rating != b.rating { return a.rating > b.rating }
            case .difficulty: if a.difficulty != b.difficulty { return a.difficulty > b.difficulty }
            }
            let x = a.title.sortKey, y = b.title.sortKey
            return x == y ? a.id.uuidString < b.id.uuidString : x < y
        }
    }

    // MARK: Synchronisation et fichiers

    /// Relit les fiches que la synchronisation vient de changer.
    func reload(_ ids: [String]) {
        let decoder = JSONDecoder.volti
        var touchedInk = false
        for id in ids {
            let parts = id.split(separator: "/").map(String.init)
            guard parts.count >= 2, let uuid = UUID(uuidString: parts[1]) else { continue }
            switch parts[0] {
            case "score":
                let s = store.read(id).flatMap { try? decoder.decode(Score.self, from: $0) }
                scores[uuid] = s?.deletedAt == nil ? s : nil
                trash[uuid] = s?.deletedAt == nil ? nil : s
            case "setlist": setlists[uuid] = store.read(id).flatMap { try? decoder.decode(Setlist.self, from: $0) }
            case "stamp": stamps[uuid] = store.read(id).flatMap { try? decoder.decode(CustomStamp.self, from: $0) }
            case "ink": touchedInk = true
            default: break
            }
        }
        if touchedInk { inkRevision += 1 }
    }

    func reloadEverything() {
        loadAll()
        inkRevision += 1
    }

    /// Supprime les fichiers qu'aucune partition n'utilise plus.
    func purgeUnusedFiles() {
        var used = Set<String>()
        for s in Array(scores.values) + Array(trash.values) { for ref in [s.file] + s.audio.map(\.file) + (s.kit.map { [$0] } ?? []) { used.insert("\(ref.hash).\(ref.ext)") } }
        let directory = blobs.directory
        Task.detached(priority: .utility) {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in files where !used.contains(file.lastPathComponent) {
                // Un import en cours a pu déposer son fichier avant sa fiche : on laisse les fichiers récents.
                let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                if Date().timeIntervalSince(date) > 600 { try? FileManager.default.removeItem(at: file) }
            }
        }
    }

    private func write<T: Encodable>(_ id: String, _ value: T) {
        do {
            try store.write(id, JSONEncoder.volti.encode(value))
            onLocalChange()
        } catch {
            onFailure("Impossible d'enregistrer : \(error.localizedDescription)")
        }
    }

    private func remove(_ id: String) {
        do {
            try store.delete(id)
            onLocalChange()
        } catch {
            onFailure("Impossible de supprimer : \(error.localizedDescription)")
        }
    }
}

enum LibraryFilter: Hashable, Sendable {
    case all, recent, favorites
    case composer(String), genre(String), tag(String)

    func accepts(_ s: Score, local: LocalScoreState?) -> Bool {
        switch self {
        case .all: true
        case .recent: local?.openedAt != nil
        case .favorites: s.isFavorite
        case let .composer(c): s.composer == c
        case let .genre(g): s.genre == g
        case let .tag(t): s.tags.contains(t)
        }
    }

    var title: String {
        switch self {
        case .all: "Partitions"
        case .recent: "Récentes"
        case .favorites: "Favoris"
        case let .composer(c): c
        case let .genre(g): g
        case let .tag(t): t
        }
    }
}
