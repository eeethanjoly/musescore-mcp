#if DEBUG
import SwiftUI

/// Démarrage pour les tests d'interface : une bibliothèque neuve, avec les exemples, dans un dossier à part.
@MainActor
struct TestLaunch {
    let arguments: [String]

    static var current: TestLaunch? {
        let a = ProcessInfo.processInfo.arguments
        return a.contains("-essai") ? TestLaunch(arguments: a) : nil
    }

    func prepare() throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("VoltiEssai", isDirectory: true)
        if !arguments.contains("-garder") { try? FileManager.default.removeItem(at: root) }
        let name = "volti.essai"
        guard let defaults = UserDefaults(suiteName: name) else { throw CocoaError(.featureUnsupported) }
        if !arguments.contains("-garder") { defaults.removePersistentDomain(forName: name) }
        let app = try AppModel(root: root, defaults: defaults)
        if arguments.contains("-exemples") {
            Task {
                await app.addExamples()
                if arguments.contains("-sans-minutage") {
                    // Comme de simples PDF : les mesures doivent se trouver toutes seules.
                    for id in app.library.scores.keys {
                        app.library.update(id) { $0.timing = nil; $0.audio = []; $0.kit = nil; $0.beat = Beat(bpm: 160, beatsPerBar: 4) }
                    }
                }
                let scores = app.library.find(.all, text: "", sort: .title)
                if let first = scores.first {
                    app.library.update(first.id) { $0.isFavorite = true; $0.rating = 4 }
                }
                var list = Setlist(title: "Audition de décembre", date: Date(timeIntervalSince1970: 1_797_000_000),
                                   entries: scores.map { SetlistEntry(score: $0.id) })
                list.entries.insert(SetlistEntry(score: nil, note: "Saluer, régler le tabouret"), at: min(1, list.entries.count))
                app.library.save(list)
                if arguments.contains("-travail") {
                    for (i, s) in scores.enumerated() {
                        for (day, minutes) in [(0, 6.0), (1, 9), (2, 4), (3, 12), (5, 7), (6, 10)] {
                            let date = Calendar.current.date(byAdding: .day, value: -day, to: Date()) ?? Date()
                            app.library.addPractice(minutes * 60 / Double(i + 1), to: s.id, on: date)
                        }
                    }
                }
            }
        }
        return app
    }
}
#endif
