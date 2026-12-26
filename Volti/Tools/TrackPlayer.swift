import AVFoundation
import Observation

/// Lit l'enregistrement lié à une partition : vitesse sans changer la hauteur, transposition,
/// boucle sans trou, et tournes de page qui suivent la musique.
@MainActor @Observable
final class TrackPlayer {
    private(set) var track: AudioTrack?
    private(set) var score: UUID?
    private(set) var isPlaying = false
    private(set) var time = 0.0
    private(set) var duration = 0.0
    private(set) var failure: String?

    /// 0,5 à 1,5.
    var rate = 1.0 { didSet { pitch.rate = Float(rate) } }
    /// En demi-tons.
    var semitones = 0 { didSet { pitch.pitch = Float(semitones * 100) } }
    var loop: ClosedRange<Double>? { didSet { if loop != oldValue, isPlaying { restart(at: time) } } }
    /// On note chaque tourne faite pendant la lecture, pour la rejouer ensuite.
    var isRecordingTurns = false { didSet { if isRecordingTurns, !oldValue { recorded = [] } } }
    private(set) var recorded: [TurnCue] = []

    @ObservationIgnored var onTurn: (UUID) -> Void = { _ in }
    /// Trente fois par seconde pendant la lecture, et à chaque saut.
    @ObservationIgnored var onTime: (Double) -> Void = { _ in }
    /// Sans le son : la mesure en cours et les tournes suivent quand même.
    var isMuted = false { didSet { node.volume = isMuted ? 0 : 1 } }

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let node = AVAudioPlayerNode()
    @ObservationIgnored private let pitch = AVAudioUnitTimePitch()
    @ObservationIgnored private var file: AVAudioFile?
    @ObservationIgnored private var clock = LoopClock(start: 0, loop: nil, duration: 0)
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var isFollowing = false

    init() {
        engine.attach(node)
        engine.attach(pitch)
    }

    func load(_ track: AudioTrack, score: UUID, url: URL) {
        guard self.track?.id != track.id || self.score != score else { self.track = track; return }
        unload()
        do {
            let file = try AVAudioFile(forReading: url)
            self.file = file
            engine.connect(node, to: pitch, format: file.processingFormat)
            engine.connect(pitch, to: engine.mainMixerNode, format: file.processingFormat)
            duration = Double(file.length) / file.processingFormat.sampleRate
            self.track = track
            self.score = score
            failure = nil
        } catch {
            failure = "Ce fichier audio ne peut pas être lu."
        }
    }

    func unload() {
        pause()
        node.stop()
        engine.stop()
        file = nil
        track = nil
        score = nil
        time = 0
        duration = 0
        loop = nil
        recorded = []
        isRecordingTurns = false
        isMuted = false
    }

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard file != nil, !isPlaying else { return }
        if time >= duration - 0.05 { time = loop?.lowerBound ?? 0 }
        AudioSession.playback()
        do {
            if !engine.isRunning { try engine.start() }
            isPlaying = true
            restart(at: time)
            startTicker()
        } catch {
            failure = "Le son ne démarre pas : \(error.localizedDescription)"
        }
    }

    func pause() {
        guard isPlaying else { return }
        time = currentTime()
        generation += 1
        node.stop()
        engine.pause()
        ticker?.cancel()
        isPlaying = false
    }

    func seek(to t: Double) {
        time = min(max(t, 0), max(duration - 0.01, 0))
        if isPlaying { restart(at: time) }
        onTime(time)
    }

    /// Le lecteur vient de tourner une page.
    func noteTurn(to page: UUID?) {
        guard isRecordingTurns, isPlaying, !isFollowing, let page else { return }
        recorded.append(TurnCue(time: (currentTime() * 100).rounded() / 100, page: page))
    }

    func forgetTurns() { recorded = [] }

    // MARK: Détails

    private func restart(at t: Double) {
        guard let file, isPlaying else { return }
        generation += 1
        node.stop()
        clock = LoopClock(start: t, loop: loop, duration: duration)
        schedule(from: t, to: t + clock.firstLeg, of: file)
        if let loop, t < loop.upperBound, loop.upperBound - loop.lowerBound > 0.05 {
            // Toujours deux tours d'avance : la boucle s'enchaîne sans le moindre trou.
            queueLoop(loop, of: file, generation: generation)
            queueLoop(loop, of: file, generation: generation)
        }
        node.play()
    }

    private func queueLoop(_ loop: ClosedRange<Double>, of file: AVAudioFile, generation g: Int) {
        schedule(from: loop.lowerBound, to: loop.upperBound, of: file) { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == g, self.isPlaying else { return }
                self.queueLoop(loop, of: file, generation: g)
            }
        }
    }

    private func schedule(from a: Double, to b: Double, of file: AVAudioFile, done: (@Sendable () -> Void)? = nil) {
        let rate = file.processingFormat.sampleRate
        let start = AVAudioFramePosition(max(a, 0) * rate)
        let count = AVAudioFramePosition(b * rate) - start
        guard count > 0, start < file.length else { return }
        let frames = AVAudioFrameCount(min(count, file.length - start))
        node.scheduleSegment(file, startingFrame: start, frameCount: frames, at: nil, completionCallbackType: .dataConsumed) { _ in done?() }
    }

    private func currentTime() -> Double {
        guard isPlaying, let render = node.lastRenderTime, let played = node.playerTime(forNodeTime: render), played.sampleRate > 0 else { return time }
        return clock.position(afterPlaying: Double(played.sampleTime) / played.sampleRate)
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, self.isPlaying, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        let before = time
        time = currentTime()
        onTime(time)
        if loop == nil, time >= duration - 0.02 {
            pause()
            time = 0
            return
        }
        guard !isRecordingTurns, let turns = track?.turns, time > before else { return }
        if let cue = turns.last(where: { $0.time > before && $0.time <= time }) {
            isFollowing = true
            onTurn(cue.page)
            isFollowing = false
        }
    }
}

/// Enregistre une répétition.
@MainActor @Observable
final class PracticeRecorder {
    private(set) var isRecording = false
    private(set) var elapsed = 0.0
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var ticker: Task<Void, Never>?

    func start() async throws {
        guard !isRecording else { return }
        guard await AudioSession.microphoneAllowed() else { throw RecorderFailure.denied }
        try AudioSession.beginRecording()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        let settings: [String: Any] = [AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
                                       AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
        do {
            let r = try AVAudioRecorder(url: url, settings: settings)
            guard r.record() else { throw RecorderFailure.failed }
            recorder = r
            isRecording = true
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self, let r = self.recorder else { return }
                    self.elapsed = r.currentTime
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        } catch {
            AudioSession.endRecording()
            throw error
        }
    }

    /// Renvoie le fichier et sa durée.
    func stop() -> (url: URL, duration: Double)? {
        guard let recorder else { return nil }
        let length = recorder.currentTime
        recorder.stop()
        ticker?.cancel()
        self.recorder = nil
        isRecording = false
        elapsed = 0
        AudioSession.endRecording()
        return (recorder.url, length)
    }

    enum RecorderFailure: LocalizedError {
        case denied, failed
        var errorDescription: String? {
            switch self {
            case .denied: "Volti n'a pas accès au micro. Autorise-le dans Réglages, Confidentialité, Micro."
            case .failed: "L'enregistrement n'a pas démarré."
            }
        }
    }
}
