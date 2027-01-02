import Foundation
import Observation
import UIKit

/// Ce qu'une touche de pédale ou de clavier peut déclencher.
enum PedalAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, next, previous, nextPiece, previousPiece, firstPage, metronome, playPause, controls, guide

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: "Rien"
        case .next: "Page suivante"
        case .previous: "Page précédente"
        case .nextPiece: "Morceau suivant"
        case .previousPiece: "Morceau précédent"
        case .firstPage: "Retour au début"
        case .metronome: "Métronome marche / arrêt"
        case .playPause: "Audio lecture / pause"
        case .controls: "Afficher les commandes"
        case .guide: "Suivre au métronome"
        }
    }
}

/// L'outil de dessin, gardé d'une séance à l'autre.
struct SavedTool: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case pen, pencil, marker, fountain, monoline, crayon, watercolor, eraser, lasso }
    var kind: Kind = .pen
    var color: String = "D8402B"
    var width: Double = 3
}

/// Un tampon dessiné par le musicien.
struct CustomStamp: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var key: String
    var size: Double
    var addedAt: Date?
}

struct Preferences: Codable, Equatable, Sendable {
    var portrait: LayoutMode = .single
    var landscape: LayoutMode = .double
    var coverAlone = false
    var paper: Paper = .white
    var autoCrop = true
    var animateTurns = true
    var keepAwake = true
    /// Le stylet écrit à tout moment, sans passer par le mode annotation.
    var pencilWrites = true
    /// Part de l'écran, de chaque côté, qui tourne la page au toucher.
    var tapZone = 0.3
    var showsLinks = true
    var scrollSpeed = 24.0

    /// Touche (code HID du clavier) → action.
    var pedal: [Int: PedalAction] = Preferences.defaultPedal
    /// Geste MIDI (« note60 », « cc64 »…) → action.
    var midi: [String: PedalAction] = [:]
    var midiChannel = 1
    var face: FaceGesture = .off
    var faceSensitivity = 0.5

    var naming: NoteNaming = .french
    var a4 = 440.0
    var transposition: Transposition = .concert
    var clickSound = 0
    var clickVolume = 0.8
    var visualBeat = true
    /// Mesures pour rien avant de suivre la partition.
    var countIn = 1
    /// Pendant le suivi, le métronome sonne toujours, ou seulement au décompte.
    var clicksWhileGuiding = true
    /// Refaire les passages entre barres de reprise trouvées dans le PDF.
    var playRepeats = true
    var tool = SavedTool()
    /// Avant la version 3.1, les tampons restaient sur l'appareil ; ils passent dans la bibliothèque au lancement.
    var stamps: [CustomStamp] = []

    var librarySort: LibrarySort = .title
    var libraryAsList = false
    /// Minutes de travail visées par jour (0 = pas d'objectif).
    var dailyGoal = 20

    /// Les pédales du commerce se font passer pour un clavier : flèches, page haut/bas, espace, retour.
    static let defaultPedal: [Int: PedalAction] = [
        0x4F: .next, 0x51: .next, 0x4E: .next, 0x2C: .next, 0x28: .next,       // droite, bas, page suivante, espace, retour
        0x50: .previous, 0x52: .previous, 0x4B: .previous, 0x2A: .previous,    // gauche, haut, page précédente, effacement
    ]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Preferences()
        portrait = c.or(.portrait, d.portrait)
        landscape = c.or(.landscape, d.landscape)
        coverAlone = c.or(.coverAlone, d.coverAlone)
        paper = c.or(.paper, d.paper)
        autoCrop = c.or(.autoCrop, d.autoCrop)
        animateTurns = c.or(.animateTurns, d.animateTurns)
        keepAwake = c.or(.keepAwake, d.keepAwake)
        pencilWrites = c.or(.pencilWrites, d.pencilWrites)
        tapZone = min(max(c.or(.tapZone, d.tapZone), 0.1), 0.5)
        showsLinks = c.or(.showsLinks, d.showsLinks)
        scrollSpeed = min(max(c.or(.scrollSpeed, d.scrollSpeed), 4), 160)
        pedal = c.or(.pedal, d.pedal)
        face = c.or(.face, d.face)
        faceSensitivity = min(max(c.or(.faceSensitivity, d.faceSensitivity), 0), 1)
        naming = c.or(.naming, d.naming)
        a4 = min(max(c.or(.a4, d.a4), 392), 470)
        transposition = c.or(.transposition, d.transposition)
        clickSound = c.or(.clickSound, d.clickSound)
        clickVolume = min(max(c.or(.clickVolume, d.clickVolume), 0), 1)
        visualBeat = c.or(.visualBeat, d.visualBeat)
        countIn = min(max(c.or(.countIn, d.countIn), 0), 4)
        clicksWhileGuiding = c.or(.clicksWhileGuiding, d.clicksWhileGuiding)
        playRepeats = c.or(.playRepeats, d.playRepeats)
        midi = c.or(.midi, d.midi)
        midiChannel = min(max(c.or(.midiChannel, d.midiChannel), 1), 16)
        tool = c.or(.tool, d.tool)
        stamps = c.or(.stamps, d.stamps)
        librarySort = c.or(.librarySort, d.librarySort)
        libraryAsList = c.or(.libraryAsList, d.libraryAsList)
        dailyGoal = min(max(c.or(.dailyGoal, d.dailyGoal), 0), 600)
    }
}

enum LibrarySort: String, Codable, CaseIterable, Identifiable, Sendable {
    case title, composer, added, opened, rating, difficulty

    var id: String { rawValue }

    var label: String {
        switch self {
        case .title: "Titre"
        case .composer: "Compositeur"
        case .added: "Ajout récent"
        case .opened: "Joué récemment"
        case .rating: "Note"
        case .difficulty: "Difficulté"
        }
    }
}

@MainActor @Observable
final class PreferenceStore {
    var value: Preferences {
        didSet { if value != oldValue { save() } }
    }

    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "preferences"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let v = try? JSONDecoder.volti.decode(Preferences.self, from: data) {
            value = v
        } else {
            value = Preferences()
        }
    }

    private func save() {
        if let data = try? JSONEncoder.volti.encode(value) { defaults.set(data, forKey: Self.key) }
    }
}
