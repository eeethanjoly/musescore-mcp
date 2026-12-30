import AppIntents

/// Siri, l'app Raccourcis et le bouton Action : ouvrir une partition ou une setlist, lancer un outil.
struct ScoreEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Partition"
    static let defaultQuery = ScoreQuery()

    var id: UUID
    var title: String
    var composer: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(composer)") }

    init(_ s: Score) { id = s.id; title = s.title; composer = s.composer }
}

struct ScoreQuery: EntityStringQuery {
    @MainActor func entities(for ids: [UUID]) async throws -> [ScoreEntity] { ids.compactMap { AppModel.current?.library.scores[$0] }.map(ScoreEntity.init) }
    @MainActor func entities(matching text: String) async throws -> [ScoreEntity] { (AppModel.current?.library.find(.all, text: text, sort: .title) ?? []).prefix(40).map(ScoreEntity.init) }
    @MainActor func suggestedEntities() async throws -> [ScoreEntity] { (AppModel.current?.library.find(.recent, text: "", sort: .opened) ?? []).prefix(12).map(ScoreEntity.init) }
}

struct SetlistEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Setlist"
    static let defaultQuery = SetlistQuery()

    var id: UUID
    var title: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }

    init(_ s: Setlist) { id = s.id; title = s.title }
}

struct SetlistQuery: EntityStringQuery {
    @MainActor func entities(for ids: [UUID]) async throws -> [SetlistEntity] { ids.compactMap { AppModel.current?.library.setlists[$0] }.map(SetlistEntity.init) }
    @MainActor func entities(matching text: String) async throws -> [SetlistEntity] {
        (AppModel.current?.library.sortedSetlists ?? []).filter { $0.title.searchable.contains(text.searchable) }.map(SetlistEntity.init)
    }
    @MainActor func suggestedEntities() async throws -> [SetlistEntity] { (AppModel.current?.library.sortedSetlists ?? []).map(SetlistEntity.init) }
}

private struct Missing: Error, CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource { "Volti ne trouve plus cet élément." }
}

struct OpenScoreIntent: AppIntent {
    static let title: LocalizedStringResource = "Ouvrir une partition"
    static let openAppWhenRun = true
    @Parameter(title: "Partition") var score: ScoreEntity

    @MainActor func perform() async throws -> some IntentResult {
        guard let app = AppModel.current, let found = app.library.scores[score.id] else { throw Missing() }
        app.reader?.close()
        app.open(found)
        return .result()
    }
}

struct PlaySetlistIntent: AppIntent {
    static let title: LocalizedStringResource = "Jouer une setlist"
    static let openAppWhenRun = true
    @Parameter(title: "Setlist") var setlist: SetlistEntity

    @MainActor func perform() async throws -> some IntentResult {
        guard let app = AppModel.current, let found = app.library.setlists[setlist.id] else { throw Missing() }
        app.reader?.close()
        app.play(found)
        return .result()
    }
}

struct MetronomeIntent: AppIntent {
    static let title: LocalizedStringResource = "Lancer le métronome"
    static let openAppWhenRun = true
    @Parameter(title: "Tempo", inclusiveRange: (20, 300)) var bpm: Int?

    @MainActor func perform() async throws -> some IntentResult {
        guard let app = AppModel.current else { throw Missing() }
        if let bpm { app.metronome.beat.bpm = Double(bpm) }
        app.metronome.start()
        return .result()
    }
}

struct VoltiShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenScoreIntent(), phrases: ["Ouvre \(\.$score) dans \(.applicationName)", "Ouvrir une partition dans \(.applicationName)"], shortTitle: "Ouvrir une partition", systemImageName: "music.note")
        AppShortcut(intent: PlaySetlistIntent(), phrases: ["Joue \(\.$setlist) dans \(.applicationName)", "Jouer une setlist dans \(.applicationName)"], shortTitle: "Jouer une setlist", systemImageName: "list.number")
        AppShortcut(intent: MetronomeIntent(), phrases: ["Lance le métronome de \(.applicationName)"], shortTitle: "Métronome", systemImageName: "metronome")
    }
}
