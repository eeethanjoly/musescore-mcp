import AVFoundation
import Observation

/// L'accordeur : écoute le micro et donne la note la plus proche, avec son écart.
@MainActor @Observable
final class Tuner {
    enum State: Equatable { case off, listening, denied, failed(String) }

    private(set) var state: State = .off
    private(set) var frequency: Double?
    private(set) var clarity = 0.0

    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var smoother = PitchSmoother()
    @ObservationIgnored private var lastHeard = Date.distantPast
    @ObservationIgnored private var tapped = false

    func start() async {
        guard state != .listening else { return }
        guard await AudioSession.microphoneAllowed() else { state = .denied; return }
        do {
            try AudioSession.beginRecording()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                AudioSession.endRecording()
                state = .failed("Aucun micro disponible.")
                return
            }
            let listener = TunerListener(sampleRate: format.sampleRate) { [weak self] reading in
                Task { @MainActor in self?.receive(reading) }
            }
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in listener.feed(buffer) }
            tapped = true
            try engine.start()
            state = .listening
        } catch {
            stop()
            state = .failed("Le micro ne répond pas : \(error.localizedDescription)")
        }
    }

    func stop() {
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            tapped = false
            AudioSession.endRecording()
        }
        state = .off
        frequency = nil
        smoother.reset()
    }

    private func receive(_ reading: PitchDetector.Reading?) {
        guard state == .listening else { return }
        if let reading, reading.clarity > 0.7 {
            frequency = smoother.add(reading.frequency)
            clarity = reading.clarity
            lastHeard = Date()
        } else if Date().timeIntervalSince(lastHeard) > 1.2 {
            frequency = nil // la dernière note reste affichée un instant après le silence
            smoother.reset()
        }
    }
}

/// Travaille dans le fil du micro : garde les derniers échantillons et lance la détection.
private final class TunerListener: @unchecked Sendable {
    private let detector: PitchDetector
    private let deliver: @Sendable (PitchDetector.Reading?) -> Void
    private var window: [Float] = []

    init(sampleRate: Double, deliver: @escaping @Sendable (PitchDetector.Reading?) -> Void) {
        detector = PitchDetector(sampleRate: sampleRate)
        self.deliver = deliver
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData?[0] else { return }
        window.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
        let length = detector.recommendedLength
        guard window.count >= length else { return }
        if window.count > length { window.removeFirst(window.count - length) }
        deliver(detector.detect(window))
        window.removeFirst(length / 2)
    }
}
