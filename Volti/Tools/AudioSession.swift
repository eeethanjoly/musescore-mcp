import AVFoundation

/// Une seule porte vers la session audio : le métronome, l'accordeur et le lecteur ne se marchent pas dessus.
@MainActor
enum AudioSession {
    private static var recording = 0

    static func playback() {
        guard recording == 0 else { return }
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setActive(true)
    }

    static func beginRecording() throws {
        recording += 1
        let s = AVAudioSession.sharedInstance()
        // Mode « measurement » : pas de traitement de la voix, qui fausserait l'accordeur.
        try s.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        try s.setActive(true)
    }

    static func endRecording() {
        recording = max(recording - 1, 0)
        if recording == 0 { playback() }
    }

    static func microphoneAllowed() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: true
        case .denied: false
        default: await AVAudioApplication.requestRecordPermission()
        }
    }
}
