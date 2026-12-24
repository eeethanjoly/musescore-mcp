import Foundation

enum NoteNaming: String, Codable, CaseIterable, Sendable { case french, letters }

/// Une hauteur sur le clavier tempéré (numéro MIDI) et l'écart en centièmes.
struct Pitch: Equatable, Sendable {
    var midi: Int
    var cents: Double

    init(midi: Int, cents: Double = 0) {
        self.midi = midi
        self.cents = cents
    }

    init?(frequency: Double, a4: Double = 440) {
        guard frequency > 0, a4 > 0 else { return nil }
        let exact = 69 + 12 * log2(frequency / a4)
        let nearest = exact.rounded()
        midi = Int(nearest)
        cents = (exact - nearest) * 100
    }

    func frequency(a4: Double = 440) -> Double {
        a4 * pow(2, (Double(midi - 69) + cents / 100) / 12)
    }

    static let french = ["Do", "Do♯", "Ré", "Mi♭", "Mi", "Fa", "Fa♯", "Sol", "La♭", "La", "Si♭", "Si"]
    static let letters = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]

    static func name(ofClass pc: Int, naming: NoteNaming) -> String {
        let i = ((pc % 12) + 12) % 12
        return naming == .french ? french[i] : letters[i]
    }

    func name(_ naming: NoteNaming) -> String { Self.name(ofClass: midi, naming: naming) }

    /// Octave scientifique pour les lettres (A4 = 440), française pour do-ré-mi (La3 = 440).
    func octave(_ naming: NoteNaming) -> Int {
        let scientific = Int(floor(Double(midi) / 12)) - 1
        return naming == .french ? scientific - 1 : scientific
    }

    var isBlackKey: Bool { [1, 3, 6, 8, 10].contains(((midi % 12) + 12) % 12) }
}

/// Instrument transpositeur : ce qu'il lit quand sonne un do.
enum Transposition: Int, Codable, CaseIterable, Sendable {
    case concert = 0, bFlat = 2, eFlat = 9, f = 7

    var label: String {
        switch self {
        case .concert: "Ut (piano, violon, flûte…)"
        case .bFlat: "Si♭ (clarinette, trompette…)"
        case .eFlat: "Mi♭ (sax alto…)"
        case .f: "Fa (cor…)"
        }
    }
}

/// Le temps du métronome, calculé en échantillons : aucune dérive, même après une heure.
struct ClickTimeline: Equatable, Sendable {
    enum Accent: Sendable { case bar, beat, subdivision }

    var sampleRate: Double
    var beat: Beat

    var samplesPerClick: Double { sampleRate * 60 / beat.bpm / Double(beat.subdivision) }

    func startSample(ofClick n: Int) -> Int { Int((Double(n) * samplesPerClick).rounded()) }

    func accent(ofClick n: Int) -> Accent {
        guard n % beat.subdivision == 0 else { return .subdivision }
        let beatIndex = n / beat.subdivision
        return beat.beatsPerBar > 1 && beatIndex % beat.beatsPerBar == 0 ? .bar : .beat
    }

    /// Temps de la mesure (0, 1, 2…) auquel appartient un clic.
    func beatInBar(ofClick n: Int) -> Int { (n / beat.subdivision) % beat.beatsPerBar }
}

/// Tempo tapé du doigt : moyenne des derniers intervalles, remise à zéro après une pause.
struct TapTempo: Sendable {
    private var taps: [TimeInterval] = []

    mutating func tap(at time: TimeInterval) -> Double? {
        if let last = taps.last, time - last > 2.5 || time < last { taps.removeAll() }
        taps.append(time)
        if taps.count > 8 { taps.removeFirst(taps.count - 8) }
        guard taps.count >= 2, let first = taps.first, let last = taps.last, last > first else { return nil }
        let bpm = 60 * Double(taps.count - 1) / (last - first)
        return min(max(bpm, Beat.bpmRange.lowerBound), Beat.bpmRange.upperBound).rounded()
    }
}

enum TempoName {
    static func italian(_ bpm: Double) -> String {
        switch bpm {
        case ..<45: "Grave"
        case ..<60: "Largo"
        case ..<66: "Larghetto"
        case ..<76: "Adagio"
        case ..<98: "Andante"
        case ..<112: "Moderato"
        case ..<120: "Allegretto"
        case ..<156: "Allegro"
        case ..<176: "Vivace"
        case ..<200: "Presto"
        default: "Prestissimo"
        }
    }
}
