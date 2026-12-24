import Foundation

enum FaceGesture: String, Codable, CaseIterable, Sendable {
    case off, mouth, wink, tilt

    var label: String {
        switch self {
        case .off: "Désactivé"
        case .mouth: "Bouche à droite / à gauche"
        case .wink: "Clin d'œil droit / gauche"
        case .tilt: "Tête penchée à droite / à gauche"
        }
    }
}

/// Transforme des mesures bruitées du visage en tournes de page nettes.
/// Une tourne exige un geste tenu, puis un retour au repos : pas de double tourne.
struct FaceTurnDetector: Sendable {
    enum Turn: Equatable, Sendable { case next, previous }

    var threshold: Double = 0.45
    var holdTime: TimeInterval = 0.18
    var restTime: TimeInterval = 0.25

    private var candidate: Turn?
    private var since: TimeInterval = 0
    private var locked = false
    private var restSince: TimeInterval?

    init(threshold: Double = 0.45) { self.threshold = threshold }

    /// - Parameters:
    ///   - right: force du geste « page suivante » (0...1).
    ///   - left: force du geste « page précédente » (0...1).
    mutating func feed(right: Double, left: Double, at time: TimeInterval) -> Turn? {
        let now: Turn?
        if right > threshold, right > left * 1.6 { now = .next }
        else if left > threshold, left > right * 1.6 { now = .previous }
        else { now = nil }

        if locked {
            if max(right, left) < threshold * 0.6 {
                let start = restSince ?? time
                restSince = start
                if time - start >= restTime { locked = false; restSince = nil; candidate = nil }
            } else {
                restSince = nil
            }
            return nil
        }
        guard let now else { candidate = nil; return nil }
        if candidate != now {
            candidate = now
            since = time
            return nil
        }
        guard time - since >= holdTime else { return nil }
        locked = true
        restSince = nil
        return now
    }
}
