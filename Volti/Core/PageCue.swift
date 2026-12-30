import Foundation

/// « Voici la page que je joue » : ce que l'iPad qui dirige envoie aux autres.
struct PageCue: Codable, Equatable, Sendable {
    var score: UUID
    /// Empreinte du PDF : reconnaît la même partition importée à part sur l'autre iPad.
    var hash: String
    var title: String
    var composer: String
    var page: UUID
    /// Page du PDF (0 = première), `nil` pour une page blanche.
    var source: Int?
    var index: Int
    var half: Bool = false
    /// Deux iPad côte à côte : celui qui suit montre la page d'après.
    var isSpread: Bool = false

    /// Page à montrer sur l'iPad qui suit.
    func target(in pages: [PageRef]) -> ReadingPosition? {
        guard !pages.isEmpty else { return nil }
        let here = pages.firstIndex { $0.id == page } ?? source.flatMap { s in pages.firstIndex { $0.source == s } } ?? min(max(index, 0), pages.count - 1)
        guard isSpread else { return ReadingPosition(page: here, half: half) }
        return here + 1 < pages.count ? ReadingPosition(page: here + 1) : nil
    }
}

enum LinkMessage: Codable, Equatable, Sendable {
    case cue(PageCue)
    /// « Je n'ai pas cette partition, envoie-la-moi. »
    case need(UUID)
}

/// Un tampon dessiné à la main, rangé dans une simple ligne de texte : « trace|épaisseur|x,y;x,y|x,y… ».
/// Le dessin est centré sur (0, 0) et son plus grand côté mesure 1.
struct TraceShape: Equatable, Sendable {
    struct Point: Equatable, Sendable { var x: Double; var y: Double }

    var width: Double
    var strokes: [[Point]]

    /// - Parameter width: épaisseur du trait, dans l'unité des points.
    init?(strokes raw: [[Point]], width: Double) {
        let all = raw.flatMap { $0 }
        guard let left = all.map(\.x).min(), let right = all.map(\.x).max(), let top = all.map(\.y).min(), let bottom = all.map(\.y).max() else { return nil }
        let side = max(right - left, bottom - top, width)
        guard side > 0 else { return nil }
        self.width = min(max(width / side, 0.01), 0.5)
        strokes = raw.compactMap { stroke in
            var kept: [Point] = []
            for (i, p) in stroke.enumerated() {
                let q = Point(x: (p.x - (left + right) / 2) / side, y: (p.y - (top + bottom) / 2) / side)
                // Assez de points pour la courbe, pas plus.
                if let last = kept.last, i < stroke.count - 1, abs(q.x - last.x) + abs(q.y - last.y) < 0.018 { continue }
                kept.append(q)
            }
            return kept.isEmpty ? nil : kept
        }
    }

    init?(key: String) {
        let parts = key.split(separator: "|")
        guard parts.count >= 3, parts[0] == "trace", let w = Double(parts[1]), w > 0, w <= 0.5, key.count < 60_000 else { return nil }
        width = w
        strokes = parts.dropFirst(2).map { stroke in
            stroke.split(separator: ";").compactMap { pair in
                let v = pair.split(separator: ",").compactMap { Double($0) }
                return v.count == 2 && abs(v[0]) <= 1 && abs(v[1]) <= 1 ? Point(x: v[0], y: v[1]) : nil
            }
        }.filter { !$0.isEmpty }
        if strokes.isEmpty { return nil }
    }

    var key: String {
        func short(_ v: Double) -> String { let r = (v * 1000).rounded() / 1000; return r == 0 ? "0" : "\(r)" }
        return (["trace", short(width)] + strokes.map { $0.map { "\(short($0.x)),\(short($0.y))" }.joined(separator: ";") }).joined(separator: "|")
    }
}
