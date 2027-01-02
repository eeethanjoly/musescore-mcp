import Foundation

/// Ce que l'analyse a trouvé dans un PDF, gardé d'une ouverture à l'autre : un gros recueil n'est lu qu'une fois.
/// Un fichier par PDF, dans les caches : le système peut l'effacer sans rien perdre, l'analyse recommence.
struct Analyses: Sendable {
    /// À augmenter quand `SystemFinder` change : les anciens résultats sont alors oubliés.
    static let version = 1

    let file: URL

    init(pdf: URL, clean: Int, folder: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]) {
        file = folder.appendingPathComponent("analyses", isDirectory: true)
            .appendingPathComponent("\(pdf.deletingPathExtension().lastPathComponent)-\(clean)-\(Self.version).json")
    }

    static func key(_ page: PageRef) -> String? { page.source.map { "\($0)-\(page.rotation)" } }

    func load() -> [String: [SystemBand]] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: [SystemBand]].self, from: $0) } ?? [:]
    }

    func save(_ found: [String: [SystemBand]]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(found).write(to: file, options: .atomic)
    }

    /// La prochaine page à lire : la plus proche de celle qu'on regarde. Loin d'elle, dans un gros recueil, rien ne presse.
    static func next(among left: Set<Int>, near here: Int, reach: Int) -> Int? {
        left.min { (abs($0 - here), $0) < (abs($1 - here), $1) }.flatMap { abs($0 - here) <= reach ? $0 : nil }
    }
}
