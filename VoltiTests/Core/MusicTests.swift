import Foundation
import Testing
@testable import Volti

@Suite("Hauteurs")
struct PitchTests {
    @Test("la 440") func la440() throws {
        let p = try #require(Pitch(frequency: 440))
        #expect(p.midi == 69 && abs(p.cents) < 1e-9)
        #expect(p.name(.french) == "La" && p.octave(.french) == 3)
        #expect(p.name(.letters) == "A" && p.octave(.letters) == 4)
        let sharp = try #require(Pitch(frequency: 442))
        #expect(abs(sharp.cents - 7.85) < 0.05)
        #expect(abs(try #require(Pitch(frequency: 442, a4: 442)).cents) < 1e-9)
        #expect(Pitch(frequency: 0) == nil)
    }

    static let notes: [(String, Double)] = [
        ("mi grave de contrebasse", 41.20), ("mi grave de guitare", 82.41), ("sol de violon", 196.0),
        ("la", 440), ("mi de violon", 659.26), ("do de flûte", 2093.0), ("do de piccolo", 4186.0),
    ]

    @Test("l'accordeur trouve la note à moins de 2 centièmes", arguments: notes)
    func lAccordeurTrouveLaNoteAMoinsDe2Centiemes(name: String, frequency: Double) throws {
        let rate = 48_000.0
        let detector = PitchDetector(sampleRate: rate)
        // Un son riche : fondamentale faible, harmoniques fortes, comme une vraie corde grave.
        let samples = (0..<detector.recommendedLength).map { i -> Float in
            let t = Double(i) / rate
            var v = 0.25 * sin(2 * .pi * frequency * t)
            if frequency * 2 < rate / 2 { v += 0.35 * sin(2 * .pi * frequency * 2 * t + 0.4) }
            if frequency * 3 < rate / 2 { v += 0.2 * sin(2 * .pi * frequency * 3 * t + 1.1) }
            return Float(v * 0.3)
        }
        let r = try #require(detector.detect(samples), "\(name) non détecté")
        #expect(abs(1200 * log2(r.frequency / frequency)) < 2, "\(name) : \(r.frequency)")
        #expect(r.clarity > 0.8)
    }

    @Test("le silence et le bruit ne donnent pas de note") func leSilenceEtLeBruitNeDonnentPasDeNote() {
        let d = PitchDetector(sampleRate: 48_000)
        #expect(d.detect([Float](repeating: 0, count: 4096)) == nil)
        var seed: UInt64 = 42
        let noise = (0..<4096).map { _ -> Float in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(seed >> 33) / Double(1 << 31) - 0.5) * 0.4
        }
        #expect(d.detect(noise) == nil)
    }
}

@Suite("Métronome")
struct MetronomeTests {
    @Test("aucune dérive au bout d'une heure") func aucuneDeriveAuBoutDUneHeure() {
        let t = ClickTimeline(sampleRate: 44_100, beat: Beat(bpm: 133, beatsPerBar: 4))
        let beats = 133 * 60
        #expect(t.startSample(ofClick: beats) == 44_100 * 3600)
    }

    @Test("accents d'une mesure à trois temps en croches") func accentsDUneMesureATroisTempsEnCroches() {
        let t = ClickTimeline(sampleRate: 48_000, beat: Beat(bpm: 90, beatsPerBar: 3, subdivision: 2))
        let accents = (0..<7).map { t.accent(ofClick: $0) }
        #expect(accents == [.bar, .subdivision, .beat, .subdivision, .beat, .subdivision, .bar])
        #expect((0..<7).map { t.beatInBar(ofClick: $0) } == [0, 0, 1, 1, 2, 2, 0])
    }

    @Test("tempo tapé") func tempoTape() {
        var tap = TapTempo()
        #expect(tap.tap(at: 10) == nil)
        #expect(tap.tap(at: 10.5) == 120)
        #expect(tap.tap(at: 11.0) == 120)
        #expect(tap.tap(at: 20) == nil) // longue pause : on recommence
        #expect(tap.tap(at: 21) == 60)
    }

    @Test("un tempo absurde est ramené dans les bornes") func unTempoAbsurdeEstRameneDansLesBornes() throws {
        let b = try JSONDecoder.volti.decode(Beat.self, from: Data(#"{"bpm":9000,"beatsPerBar":0,"subdivision":77}"#.utf8))
        #expect(b == Beat(bpm: 300, beatsPerBar: 1, subdivision: 4))
    }
}

@Suite("Horloges audio")
struct ClockTests {
    @Test("les clics tombent au bon échantillon") func clicks() {
        let beat = Beat(bpm: 97, beatsPerBar: 4, subdivision: 3)
        var s = ClickScheduler(beat: beat, sampleRate: 44_100)
        let t = ClickTimeline(sampleRate: 44_100, beat: beat)
        var found: [Int] = []
        for i in 0..<44_100 * 20 { if s.step() != nil { found.append(i) } }
        #expect(found.count == 97)
        for (n, at) in found.enumerated() { #expect(abs(at - t.startSample(ofClick: n)) <= 1) }
    }

    @Test("changer de tempo en marche garde la phase") func tempoChange() {
        var s = ClickScheduler(beat: Beat(bpm: 60), sampleRate: 1000)
        var found: [Int] = []
        for i in 0..<500 { if s.step() != nil { found.append(i) } }
        s.change(to: Beat(bpm: 120))
        for i in 500..<2000 { if s.step() != nil { found.append(i) } }
        #expect(found == [0, 750, 1250, 1750])
    }

    @Test("position dans une boucle") func loops() {
        let c = LoopClock(start: 8, loop: 10...14, duration: 60)
        #expect(c.position(afterPlaying: 1) == 9)
        #expect(c.position(afterPlaying: 5) == 13)
        #expect(c.position(afterPlaying: 6) == 10)
        #expect(c.position(afterPlaying: 11) == 11)
        #expect(LoopClock(start: 5, loop: nil, duration: 60).position(afterPlaying: 100) == 60)
        // Départ après la fin de la boucle : on joue simplement jusqu'au bout.
        #expect(LoopClock(start: 20, loop: 10...14, duration: 60).position(afterPlaying: 3) == 23)
    }
}
