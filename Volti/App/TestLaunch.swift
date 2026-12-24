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
                let scores = app.library.find(.all, text: "", sort: .title)
                if let first = scores.first {
                    app.library.update(first.id) { $0.isFavorite = true; $0.rating = 4 }
                }
                var list = Setlist(title: "Audition de décembre", date: Date(timeIntervalSince1970: 1_797_000_000),
                                   entries: scores.map { SetlistEntry(score: $0.id) })
                list.entries.insert(SetlistEntry(score: nil, note: "Saluer, régler le tabouret"), at: min(1, list.entries.count))
                app.library.save(list)
            }
        }
        return app
    }
}
#endif
