import AVFoundation

enum AudioLength {
    static func seconds(of url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / max(file.processingFormat.sampleRate, 1)
    }
}
