import Foundation

/// Un geste venu d'un clavier, d'un pédalier ou d'un contrôleur MIDI.
enum MIDIMessage: Hashable, Sendable {
    case note(Int), control(Int), program(Int)

    /// Lit un mot « Universal MIDI Packet ». Les relâchements ne comptent pas : on ne tourne qu'à l'appui.
    init?(word: UInt32) {
        guard word >> 28 == 2 else { return nil }
        let a = Int(word >> 8 & 0x7F), b = Int(word & 0x7F)
        switch word >> 20 & 0xF {
        case 0x9 where b > 0: self = .note(a)
        case 0xB where b >= 64 && a < 120: self = .control(a)
        case 0xC: self = .program(a)
        default: return nil
        }
    }

    /// Clé stable pour les réglages : « note60 », « cc64 », « pc3 ».
    var key: String {
        switch self {
        case let .note(n): "note\(n)"
        case let .control(n): "cc\(n)"
        case let .program(n): "pc\(n)"
        }
    }

    init?(key: String) {
        let digits = key.drop { !$0.isNumber }
        guard let n = Int(digits), 0...127 ~= n else { return nil }
        switch key.dropLast(digits.count) {
        case "note": self = .note(n)
        case "cc": self = .control(n)
        case "pc": self = .program(n)
        default: return nil
        }
    }

    var label: String {
        switch self {
        case let .note(n):
            "\(["do", "do♯", "ré", "mi♭", "mi", "fa", "fa♯", "sol", "sol♯", "la", "si♭", "si"][n % 12])\(n / 12 - 2)"
        case .control(64): "pédale forte"
        case .control(66): "pédale tonale"
        case .control(67): "pédale douce"
        case let .control(n): "contrôle \(n)"
        case let .program(n): "programme \(n + 1)"
        }
    }

    /// Mots à envoyer pour choisir un programme (1...128) sur un canal (1...16).
    static func programChange(_ program: Int, channel: Int) -> UInt32 {
        0x20C0_0000 | UInt32(min(max(channel, 1), 16) - 1) << 16 | UInt32(min(max(program, 1), 128) - 1) << 8
    }
}
