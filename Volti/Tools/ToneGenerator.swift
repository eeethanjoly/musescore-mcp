import AVFoundation
import Observation

/// Le diapason et le clavier : des sons tenus ou frappés, fabriqués à la volée.
@MainActor @Observable
final class ToneGenerator {
    /// Notes tenues en ce moment (numéros MIDI).
    private(set) var held: Set<Int> = []

    @ObservationIgnored private let synth = Synth()
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var node: AVAudioSourceNode?

    /// Tient une note, ou l'arrête si elle sonnait déjà.
    func toggleDrone(_ midi: Int, a4: Double) {
        if held.contains(midi) { release(midi) } else { hold(midi, a4: a4) }
    }

    func hold(_ midi: Int, a4: Double) {
        guard prepare() else { return }
        held.insert(midi)
        synth.start(midi, frequency: Pitch(midi: midi).frequency(a4: a4), sustained: true)
    }

    func press(_ midi: Int, a4: Double) {
        guard prepare() else { return }
        held.insert(midi)
        synth.start(midi, frequency: Pitch(midi: midi).frequency(a4: a4), sustained: false)
    }

    func release(_ midi: Int) {
        held.remove(midi)
        synth.stop(midi)
    }

    func silence() {
        for m in held { synth.stop(m) }
        held.removeAll()
    }

    private func prepare() -> Bool {
        if engine.isRunning { return true }
        AudioSession.playback()
        if node == nil {
            let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
            let sampleRate = rate > 0 ? rate : 48_000
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return false }
            synth.sampleRate = Float(sampleRate)
            let synth = synth
            let source = AVAudioSourceNode(format: format) { _, _, frames, buffers in
                guard let out = UnsafeMutableAudioBufferListPointer(buffers).first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
                synth.render(into: out, frames: Int(frames))
                return noErr
            }
            engine.attach(source)
            engine.connect(source, to: engine.mainMixerNode, format: format)
            node = source
        }
        do { try engine.start(); return true } catch { return false }
    }
}

private final class Synth: @unchecked Sendable {
    private struct Voice {
        var midi = -1
        var phase: Float = 0
        var step: Float = 0
        var level: Float = 0
        var target: Float = 0
        var decay: Float = 1
        var sustained = true
    }

    var sampleRate: Float = 48_000
    private let lock = NSLock()
    private var voices = [Voice](repeating: Voice(), count: 12)

    func start(_ midi: Int, frequency: Double, sustained: Bool) {
        lock.withLock {
            let i = voices.firstIndex { $0.midi == midi } ?? voices.firstIndex { $0.level < 0.001 && $0.target == 0 }
                ?? voices.indices.min { voices[$0].level < voices[$1].level } ?? 0
            let level = voices[i].midi == midi ? voices[i].level : 0
            voices[i] = Voice(midi: midi, phase: 0, step: Float(frequency) / sampleRate, level: level, target: 0.22,
                              decay: sustained ? 1 : exp(-1 / (1.1 * sampleRate)), sustained: sustained)
        }
    }

    func stop(_ midi: Int) {
        lock.withLock { for i in voices.indices where voices[i].midi == midi { voices[i].target = 0; voices[i].decay = 1 } }
    }

    func render(into out: UnsafeMutablePointer<Float>, frames: Int) {
        guard lock.try() else {
            for i in 0..<frames { out[i] = 0 }
            return
        }
        defer { lock.unlock() }
        let attack = 1 - exp(-1 / (0.012 * sampleRate)), fade = 1 - exp(-1 / (0.07 * sampleRate))
        for i in 0..<frames {
            var mix: Float = 0
            for v in voices.indices where voices[v].level > 0.0002 || voices[v].target > 0 {
                let a = 2 * Float.pi * voices[v].phase
                // Orgue doux pour le son tenu, attaque plus riche pour le clavier.
                let bright: Float = voices[v].sustained ? 0.35 : 0.55 * min(voices[v].level * 5, 1)
                mix += (sin(a) + bright * sin(2 * a) + bright * 0.5 * sin(3 * a) + bright * 0.2 * sin(4 * a)) * voices[v].level
                voices[v].phase += voices[v].step
                if voices[v].phase >= 1 { voices[v].phase -= 1 }
                voices[v].level += (voices[v].target - voices[v].level) * (voices[v].target > voices[v].level ? attack : fade)
                voices[v].target *= voices[v].decay
            }
            out[i] = tanh(mix)
        }
    }
}
