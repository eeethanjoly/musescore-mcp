import Foundation

// Le modèle de Volti. Uniquement des valeurs : tout ce qui est ici se copie,
// s'encode en JSON et se synchronise tel quel.

/// Un rectangle normalisé (0...1) dans la page affichée, origine en haut à gauche.
struct CropRect: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    static let full = CropRect(x: 0, y: 0, width: 1, height: 1)

    /// Ramène le rectangle dans la page et lui garde une taille utile.
    var clamped: CropRect {
        let w = min(max(width, 0.1), 1)
        let h = min(max(height, 0.1), 1)
        return CropRect(x: min(max(x, 0), 1 - w), y: min(max(y, 0), 1 - h), width: w, height: h)
    }
}

/// Une page telle qu'on la joue : elle pointe vers une page du PDF, ou vers rien (page blanche).
struct PageRef: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var source: Int?
    var rotation: Int = 0
    var crop: CropRect?
    /// Hauteur de la coupure en mode demi-page (0 = haut, 1 = bas).
    var split: Double?

    init(id: UUID = UUID(), source: Int?, rotation: Int = 0, crop: CropRect? = nil, split: Double? = nil) {
        self.id = id
        self.source = source
        self.rotation = rotation
        self.crop = crop
        self.split = split
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        source = c.optional(.source)
        rotation = c.or(.rotation, 0)
        crop = c.optional(.crop)
        split = c.optional(.split)
    }
}

/// Un signet, éventuellement un morceau à part entière dans un recueil (avec une page de fin).
struct Bookmark: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var title: String
    var page: UUID
    var endPage: UUID?
}

/// Un renvoi : on touche le point posé sur la page, on saute à la page visée (reprises, coda…).
struct JumpLink: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var page: UUID
    var x: Double
    var y: Double
    var target: UUID
    var isReturn: Bool = false

    init(id: UUID = UUID(), page: UUID, x: Double, y: Double, target: UUID, isReturn: Bool = false) {
        self.id = id
        self.page = page
        self.x = x
        self.y = y
        self.target = target
        self.isReturn = isReturn
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        page = try c.decode(UUID.self, forKey: .page)
        x = c.or(.x, 0.5)
        y = c.or(.y, 0.5)
        target = try c.decode(UUID.self, forKey: .target)
        isReturn = c.or(.isReturn, false)
    }
}

/// Un calque d'annotations. Le contenu (encre, symboles) est rangé à part, page par page.
struct AnnotationLayer: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var isVisible: Bool = true

    init(id: UUID = UUID(), name: String, isVisible: Bool = true) {
        self.id = id
        self.name = name
        self.isVisible = isVisible
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = c.or(.name, "Calque")
        isVisible = c.or(.isVisible, true)
    }
}

/// Une tourne enregistrée pendant la lecture audio : à cet instant, on affiche cette page.
struct TurnCue: Codable, Hashable, Sendable {
    var time: Double
    var page: UUID
}

struct AudioTrack: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var title: String
    var file: FileRef
    var duration: Double
    var turns: [TurnCue] = []
    /// Joué par MuseScore : colle au minutage de la partition, mesure par mesure.
    var isTimed = false

    init(id: UUID = UUID(), title: String, file: FileRef, duration: Double, turns: [TurnCue] = [], isTimed: Bool = false) {
        self.id = id
        self.title = title
        self.file = file
        self.duration = duration
        self.turns = turns
        self.isTimed = isTimed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = c.or(.title, "Audio")
        file = try c.decode(FileRef.self, forKey: .file)
        duration = c.or(.duration, 0)
        turns = c.or(.turns, [])
        isTimed = c.or(.isTimed, false)
    }
}

/// Un fichier désigné par son empreinte : deux appareils qui ont la même empreinte ont le même fichier.
struct FileRef: Codable, Hashable, Sendable {
    var hash: String
    var ext: String
    var size: Int
}

struct Beat: Codable, Hashable, Sendable {
    var bpm: Double = 100
    var beatsPerBar: Int = 4
    /// Nombre de clics par temps : 1 = noires, 2 = croches, 3 = triolets, 4 = doubles.
    var subdivision: Int = 1

    static let bpmRange: ClosedRange<Double> = 20...300

    init(bpm: Double = 100, beatsPerBar: Int = 4, subdivision: Int = 1) {
        self.bpm = bpm
        self.beatsPerBar = beatsPerBar
        self.subdivision = subdivision
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bpm = min(max(c.or(.bpm, 100), Self.bpmRange.lowerBound), Self.bpmRange.upperBound)
        beatsPerBar = min(max(c.or(.beatsPerBar, 4), 1), 12)
        subdivision = min(max(c.or(.subdivision, 1), 1), 4)
    }
}

struct Score: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var title: String
    var composer: String = ""
    var genre: String = ""
    var tags: [String] = []
    var key: String = ""
    var rating: Int = 0
    var difficulty: Int = 0
    var notes: String = ""
    var isFavorite: Bool = false
    var addedAt: Date
    var file: FileRef
    /// Vide tant que l'app n'a pas ouvert le PDF (cas d'un dépôt depuis le PC).
    var pages: [PageRef] = []
    /// Nombre de pages du PDF la dernière fois que `pages` a été accordé avec lui.
    var sourceCount: Int = 0
    var bookmarks: [Bookmark] = []
    var links: [JumpLink] = []
    var layers: [AnnotationLayer] = []
    var audio: [AudioTrack] = []
    var beat: Beat?
    /// Durée prévue, en secondes, pour le minutage des setlists.
    var duration: Int?
    /// Place et moment de chaque mesure, si la partition vient de MuseScore.
    var timing: ScoreTiming?
    /// Le fichier MuseScore d'où elle vient : une nouvelle version la met à jour au lieu de faire un doublon.
    var origin: UUID?
    /// Paquet « .volti » déposé depuis le PC, à déballer sur l'iPad.
    var kit: FileRef?
    /// Nombre de mesures donné à la main pour une page que l'analyse lit mal.
    var bars: [String: Int] = [:]
    /// Programme MIDI (1...128) : envoyé à l'ouverture, et qui ouvre la partition quand on le reçoit.
    var program: Int?
    /// Nettoyage d'un scan : 0 = tel quel, 3 = papier bien blanc et encre bien noire.
    var clean: Int = 0
    /// À la corbeille depuis ce jour.
    var deletedAt: Date?

    init(id: UUID = UUID(), title: String, composer: String = "", addedAt: Date = Date(), file: FileRef) {
        self.id = id
        self.title = title
        self.composer = composer
        self.addedAt = addedAt.storable
        self.file = file
        self.layers = [AnnotationLayer(id: Score.defaultLayerID(for: id), name: "Mes notes")]
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = c.or(.title, "Sans titre")
        composer = c.or(.composer, "")
        genre = c.or(.genre, "")
        tags = c.or(.tags, [])
        key = c.or(.key, "")
        rating = min(max(c.or(.rating, 0), 0), 5)
        difficulty = min(max(c.or(.difficulty, 0), 0), 3)
        notes = c.or(.notes, "")
        isFavorite = c.or(.isFavorite, false)
        addedAt = c.or(.addedAt, Date(timeIntervalSince1970: 0))
        file = try c.decode(FileRef.self, forKey: .file)
        pages = c.or(.pages, [])
        sourceCount = c.or(.sourceCount, 0)
        bookmarks = c.or(.bookmarks, [])
        links = c.or(.links, [])
        layers = c.or(.layers, [])
        if layers.isEmpty { layers = [AnnotationLayer(id: Score.defaultLayerID(for: id), name: "Mes notes")] }
        audio = c.or(.audio, [])
        beat = c.optional(.beat)
        duration = c.optional(.duration)
        timing = c.optional(.timing)
        kit = c.optional(.kit)
        origin = c.optional(.origin)
        bars = c.or(.bars, [:])
        program = c.optional(.program).map { min(max($0, 1), 128) }
        clean = min(max(c.or(.clean, 0), 0), 3)
        deletedAt = c.optional(.deletedAt)
    }

    /// Le premier calque a le même identifiant sur tous les appareils, sans se concerter.
    static func defaultLayerID(for score: UUID) -> UUID {
        UUID.derived(from: "\(score.uuidString.lowercased()):layer")
    }

    /// Pages d'origine d'un PDF. Identifiants stables : deux appareils arrivent au même résultat.
    static func originalPages(for score: UUID, count: Int) -> [PageRef] {
        (0..<max(count, 0)).map {
            PageRef(id: UUID.derived(from: "\(score.uuidString.lowercased()):\($0)"), source: $0)
        }
    }

    /// Accorde la liste des pages avec le PDF : premier affichage, ou PDF remplacé par une version
    /// plus longue ou plus courte. Les pages déjà connues gardent leurs annotations.
    mutating func reconcilePages(pdfPageCount count: Int) {
        guard count > 0, count != sourceCount else { return }
        let originals = Score.originalPages(for: id, count: count)
        if count < sourceCount {
            pages.removeAll { ($0.source ?? 0) >= count && $0.source != nil }
        } else {
            let known = Set(pages.map(\.id))
            pages.append(contentsOf: originals[min(sourceCount, count)...].filter { !known.contains($0.id) })
        }
        if pages.isEmpty { pages = originals }
        sourceCount = count
        dropDanglingReferences()
    }

    func pageIndex(_ id: UUID) -> Int? { pages.firstIndex { $0.id == id } }

    /// Pages couvertes par un signet : jusqu'à sa page de fin, ou jusqu'au bout.
    func range(of bookmark: Bookmark) -> ClosedRange<Int>? {
        guard let first = pageIndex(bookmark.page) else { return nil }
        let last = bookmark.endPage.flatMap(pageIndex) ?? pages.count - 1
        return first...max(first, last)
    }

    /// Retire signets, renvois et tournes qui visent une page disparue.
    mutating func dropDanglingReferences() {
        let ids = Set(pages.map(\.id))
        bookmarks.removeAll { !ids.contains($0.page) }
        for i in bookmarks.indices where bookmarks[i].endPage.map({ !ids.contains($0) }) ?? false {
            bookmarks[i].endPage = nil
        }
        links.removeAll { !ids.contains($0.page) || !ids.contains($0.target) }
        for i in audio.indices { audio[i].turns.removeAll { !ids.contains($0.page) } }
    }
}

struct SetlistEntry: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    /// `nil` pour une pause ou un rappel (« accorder », « discours »).
    var score: UUID?
    var bookmark: UUID?
    var note: String = ""

    init(id: UUID = UUID(), score: UUID?, bookmark: UUID? = nil, note: String = "") {
        self.id = id
        self.score = score
        self.bookmark = bookmark
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        score = c.optional(.score)
        bookmark = c.optional(.bookmark)
        note = c.or(.note, "")
    }
}

struct Setlist: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var title: String
    var date: Date?
    var notes: String = ""
    var entries: [SetlistEntry] = []
    var createdAt: Date

    init(id: UUID = UUID(), title: String, date: Date? = nil, entries: [SetlistEntry] = [], createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.date = date
        self.entries = entries
        self.createdAt = createdAt.storable
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = c.or(.title, "Setlist")
        date = c.optional(.date)
        notes = c.or(.notes, "")
        entries = c.or(.entries, [])
        createdAt = c.or(.createdAt, Date(timeIntervalSince1970: 0))
    }
}

/// Un symbole ou un texte posé sur la page. Coordonnées en points de page, origine en haut à gauche.
struct Stamp: Codable, Hashable, Identifiable, Sendable {
    enum Kind: Codable, Hashable, Sendable {
        case glyph(String)
        case text(String)
        case shape(String)
    }

    var id: UUID = UUID()
    var kind: Kind
    var x: Double
    var y: Double
    /// Corps en points de page.
    var size: Double
    var rotation: Double = 0
    /// Couleur « RRGGBB ».
    var color: String = "D8402B"
}

/// Ce qu'un calque contient sur une page : l'encre (PencilKit) et les symboles.
struct LayerContent: Codable, Hashable, Sendable {
    var ink: Data = Data()
    var stamps: [Stamp] = []

    var isEmpty: Bool { ink.isEmpty && stamps.isEmpty }

    init(ink: Data = Data(), stamps: [Stamp] = []) {
        self.ink = ink
        self.stamps = stamps
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ink = c.or(.ink, Data())
        stamps = c.or(.stamps, [])
    }
}

// MARK: - Décodage tolérant

extension KeyedDecodingContainer {
    /// Valeur du champ, ou `fallback` si le champ manque ou n'a pas la forme attendue.
    /// Une fiche écrite par une version plus récente reste ainsi lisible.
    func or<T: Decodable>(_ key: Key, _ fallback: @autoclosure () -> T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback()
    }

    func optional<T: Decodable>(_ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }
}

extension Date {
    /// Arrondie au 1/64 de seconde : relue du disque, elle est exactement la même.
    var storable: Date { Date(timeIntervalSince1970: (timeIntervalSince1970 * 64).rounded() / 64) }
}

extension JSONEncoder {
    /// Clés triées : le même contenu donne toujours les mêmes octets.
    static var volti: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .millisecondsSince1970
        return e
    }
}

extension JSONDecoder {
    static var volti: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }
}
