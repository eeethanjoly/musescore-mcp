import AVFoundation
import Observation

/// Le métronome. Le son est fabriqué dans le fil audio, à l'échantillon près.
@MainActor @Observable
final class Metronome {
    var beat = Beat() { didSet { if beat != oldValue { engine.beat = beat } } }
    private(set) var isRunning = false
    /// Temps en cours (0 = premier temps de la mesure), ou `nil` à l'arrêt.
    private(set) var current: Int?

    /// Appelé une centaine de fois par seconde : temps écoulés depuis le départ.
    @ObservationIgnored var onStop: () -> Void = {}
    @ObservationIgnored var onPosition: (Double) -> Void = { _ in }
    /// Muet à partir de ce temps : on n'entend que le décompte.
    @ObservationIgnored var silentFrom: Double? { didSet { engine.silentFrom = silentFrom } }
    var position: Double { engine.position }

    @ObservationIgnored private let engine = ClickEngine()
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var taps = TapTempo()

    var volume: Double = 0.8 { didSet { engine.volume = Float(volume) } }
    var sound = 0 { didSet { engine.sound = sound } }

    static let sounds = ["Bois", "Clic", "Bip"]

    func toggle() { isRunning ? stop() : start() }

    func start() {
        guard !isRunning else { return }
        AudioSession.playback()
        engine.volume = Float(volume)
        engine.sound = sound
        guard engine.start(beat) else { return }
        isRunning = true
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let now = self.engine.currentBeat
                if now != self.current { self.current = now }
                if now != nil { self.onPosition(self.engine.position) }
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        engine.stop()
        watcher?.cancel()
        isRunning = false
        current = nil
        silentFrom = nil
        onStop()
    }

    func tap() {
        if let bpm = taps.tap(at: ProcessInfo.processInfo.systemUptime) { beat.bpm = bpm }
    }

    func nudge(_ delta: Double) {
        beat.bpm = min(max((beat.bpm + delta).rounded(), Beat.bpmRange.lowerBound), Beat.bpmRange.upperBound)
    }
}

/// Moteur de clics. Les réglages passent par un verrou très court, jamais disputé plus de quelques nanosecondes.
private final class ClickEngine: @unchecked Sendable {
    private struct Shared {
        var beat = Beat()
        var volume: Float = 0.8
        var sound = 0
        var currentBeat: Int?
        var changed = false
        var position = 0.0
        var silentFrom: Double?
    }

    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    private let lock = NSLock()
    private var shared = Shared()

    var beat: Beat {
        get { lock.withLock { shared.beat } }
        set { lock.withLock { shared.beat = newValue; shared.changed = true } }
    }
    var volume: Float {
        get { lock.withLock { shared.volume } }
        set { lock.withLock { shared.volume = newValue } }
    }
    var sound: Int {
        get { lock.withLock { shared.sound } }
        set { lock.withLock { shared.sound = newValue } }
    }
    var currentBeat: Int? { lock.withLock { shared.currentBeat } }
    var position: Double { lock.withLock { shared.position } }
    var silentFrom: Double? {
        get { lock.withLock { shared.silentFrom } }
        set { lock.withLock { shared.silentFrom = newValue } }
    }

    func start(_ beat: Beat) -> Bool {
        stop()
        lock.withLock { shared.beat = beat; shared.changed = false; shared.currentBeat = nil; shared.position = 0 }
        let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let sampleRate = rate > 0 ? rate : 48_000
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return false }
        var scheduler = ClickScheduler(beat: beat, sampleRate: sampleRate)
        var voice = ClickVoice(sampleRate: Float(sampleRate))
        // Copies locales au fil audio : mises à jour seulement quand le verrou est libre.
        var volume: Float = self.volume
        var sound = self.sound
        var silentFrom = self.silentFrom
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frames, buffers in
            guard let self else { return noErr }
            var newBeat: Int??
            if self.lock.try() {
                if self.shared.changed { scheduler.change(to: self.shared.beat); self.shared.changed = false }
                volume = self.shared.volume
                sound = self.shared.sound
                silentFrom = self.shared.silentFrom
                self.shared.position = scheduler.position
                self.lock.unlock()
            }
            let list = UnsafeMutableAudioBufferListPointer(buffers)
            guard let out = list.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            for i in 0..<Int(frames) {
                if let n = scheduler.step() {
                    let accent = scheduler.accent(of: n)
                    if silentFrom.map({ scheduler.time(of: n) < $0 }) ?? true { voice.strike(accent, sound: sound) }
                    if accent != .subdivision { newBeat = .some(scheduler.beatInBar(of: n)) }
                }
                out[i] = voice.next() * volume
            }
            if let value = newBeat, self.lock.try() {
                self.shared.currentBeat = value
                self.lock.unlock()
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        self.node = node
        do {
            try engine.start()
            return true
        } catch {
            engine.detach(node)
            self.node = nil
            return false
        }
    }

    func stop() {
        engine.stop()
        if let node { engine.detach(node) }
        node = nil
        lock.withLock { shared.currentBeat = nil }
    }
}

/// Le timbre d'un clic : une percussion courte, plus aiguë sur le premier temps.
private struct ClickVoice {
    let sampleRate: Float
    private var phase: Float = 0
    private var step: Float = 0
    private var level: Float = 0
    private var decay: Float = 0
    private var overtone: Float = 0
    private var noise: UInt32 = 0x2545F491
    private var noisy: Float = 0

    init(sampleRate: Float) { self.sampleRate = sampleRate }

    mutating func strike(_ accent: ClickTimeline.Accent, sound: Int) {
        let base: Float
        switch accent {
        case .bar: base = 1; level = 0.95
        case .beat: base = 0.72; level = 0.7
        case .subdivision: base = 0.6; level = 0.3
        }
        phase = 0
        switch sound {
        case 1: step = 2600 * base / sampleRate; decay = exp(-1 / (0.006 * sampleRate)); overtone = 0.2; noisy = 0.6
        case 2: step = 1500 * base / sampleRate; decay = exp(-1 / (0.030 * sampleRate)); overtone = 0; noisy = 0
        default: step = 1750 * base / sampleRate; decay = exp(-1 / (0.014 * sampleRate)); overtone = 0.45; noisy = 0.12
        }
    }

    mutating func next() -> Float {
        guard level > 0.0004 else { return 0 }
        noise ^= noise << 13; noise ^= noise >> 17; noise ^= noise << 5
        let hiss = Float(noise) / Float(UInt32.max) * 2 - 1
        let angle = 2 * Float.pi * phase
        let v = (sin(angle) + overtone * sin(angle * 2.76)) * (1 - noisy) + hiss * noisy
        phase += step
        if phase > 1024 { phase -= 1024 }
        level *= decay
        return v * level
    }
}
