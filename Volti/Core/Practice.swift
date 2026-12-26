import Foundation

/// Le temps passé à jouer, calculé à partir des minutes notées par partition et par jour.
struct PracticeSummary: Equatable, Sendable {
    struct Day: Equatable, Identifiable, Sendable {
        var date: Date
        var seconds: Double
        var id: Date { date }
    }

    struct Piece: Equatable, Identifiable, Sendable {
        var score: UUID
        var seconds: Double
        var id: UUID { score }
    }

    /// Du plus ancien à aujourd'hui, jours sans musique compris.
    var days: [Day]
    var pieces: [Piece]
    /// Jours d'affilée, aujourd'hui compris s'il a commencé.
    var streak: Int

    var today: Double { days.last?.seconds ?? 0 }
    var total: Double { days.reduce(0) { $0 + $1.seconds } }

    /// En dessous d'une minute, on a seulement jeté un œil.
    static let minimum = 60.0

    init(practice: [UUID: [String: Double]], today: Date, length: Int, calendar: Calendar = .current) {
        var byDay: [String: Double] = [:]
        for days in practice.values { for (day, seconds) in days { byDay[day, default: 0] += seconds } }
        func date(_ back: Int) -> Date { calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: today)) ?? today }
        func key(_ d: Date) -> String {
            let c = calendar.dateComponents([.year, .month, .day], from: d)
            return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        }
        let window = (0..<max(length, 1)).reversed().map(date)
        days = window.map { Day(date: $0, seconds: byDay[key($0)] ?? 0) }
        let keys = Set(window.map(key))
        pieces = practice.map { id, days in Piece(score: id, seconds: days.reduce(0) { keys.contains($1.key) ? $0 + $1.value : $0 }) }
            .filter { $0.seconds >= Self.minimum }
            .sorted { $0.seconds == $1.seconds ? $0.score.uuidString < $1.score.uuidString : $0.seconds > $1.seconds }
        func played(_ back: Int) -> Bool { (byDay[key(date(back))] ?? 0) >= Self.minimum }
        // La série n'est pas rompue tant que la journée n'est pas finie.
        var back = played(0) ? 0 : 1, count = 0
        while played(back), count < 5000 { count += 1; back += 1 }
        streak = count
    }
}
