import Foundation

/// Décide, échantillon par échantillon, quand le métronome doit cliquer.
/// Le tempo peut changer en marche : la phase est gardée, le temps suivant tombe juste.
struct ClickScheduler: Sendable {
    private(set) var beat: Beat
    let sampleRate: Double
    private(set) var click = 0
    private var untilNext = 0.0
    /// Temps déjà comptés avant le dernier changement de mesure.
    private var past = 0.0

    init(beat: Beat, sampleRate: Double) {
        self.beat = beat
        self.sampleRate = sampleRate
    }

    private static func interval(_ b: Beat, _ rate: Double) -> Double { rate * 60 / b.bpm / Double(b.subdivision) }

    mutating func change(to new: Beat) {
        guard new != beat else { return }
        let old = Self.interval(beat, sampleRate), next = Self.interval(new, sampleRate)
        if new.subdivision != beat.subdivision || new.beatsPerBar != beat.beatsPerBar {
            // Une autre mesure : on repart au premier temps, sur le prochain clic.
            past = (past + Double(click) / Double(beat.subdivision)).rounded(.up)
            click = 0
        }
        untilNext *= next / old
        beat = new
    }

    /// Temps écoulés depuis le départ : 3,5 = au milieu du quatrième temps. Continue de monter quand la mesure change.
    var position: Double { past + (Double(click) - untilNext / Self.interval(beat, sampleRate)) / Double(beat.subdivision) }

    /// À quel temps, depuis le départ, tombe ce clic.
    func time(of n: Int) -> Double { past + Double(n) / Double(beat.subdivision) }

    /// Avance d'un échantillon. Renvoie le numéro du clic qui commence ici, s'il y en a un.
    mutating func step() -> Int? {
        defer { untilNext -= 1 }
        guard untilNext <= 0 else { return nil }
        untilNext += Self.interval(beat, sampleRate)
        defer { click += 1 }
        return click
    }

    func accent(of n: Int) -> ClickTimeline.Accent { ClickTimeline(sampleRate: sampleRate, beat: beat).accent(ofClick: n) }
    func beatInBar(of n: Int) -> Int { ClickTimeline(sampleRate: sampleRate, beat: beat).beatInBar(ofClick: n) }
}

/// Position dans un morceau dont on boucle un passage, à partir du nombre d'échantillons joués.
struct LoopClock: Equatable, Sendable {
    /// Départ de la lecture, en secondes.
    var start: Double
    var loop: ClosedRange<Double>?
    var duration: Double

    /// Durée du premier passage, avant de reboucler.
    var firstLeg: Double {
        guard let loop, start < loop.upperBound else { return max(duration - start, 0) }
        return loop.upperBound - start
    }

    func position(afterPlaying elapsed: Double) -> Double {
        let e = max(elapsed, 0)
        guard let loop, start < loop.upperBound, loop.upperBound - loop.lowerBound > 0.05 else { return min(start + e, duration) }
        if e < firstLeg { return start + e }
        return loop.lowerBound + (e - firstLeg).truncatingRemainder(dividingBy: loop.upperBound - loop.lowerBound)
    }
}
