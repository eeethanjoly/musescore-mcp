import Foundation
import Testing
@testable import Volti

/// Une page dessinée à la main : portées de cinq lignes, reliées deux par deux par une barre.
struct FakePage {
    var width = 900, height = 1200
    var pixels: [UInt8]

    init(paper: UInt8 = 255) { pixels = [UInt8](repeating: paper, count: 900 * 1200) }

    mutating func dot(_ x: Int, _ y: Double, slope: Double) {
        let row = Int((y + slope * Double(x - width / 2)).rounded())
        if (0..<height).contains(row), (0..<width).contains(x) { pixels[row * width + x] = 30 }
    }

    mutating func system(at top: Int, staves: Int, slope: Double = 0, gap: Int = 70) {
        for s in 0..<staves {
            for line in 0..<5 { for x in 60..<840 { dot(x, Double(top + s * gap + line * 8), slope: slope) } }
        }
        let bottom = top + (staves - 1) * gap + 32
        if staves > 1 { for y in top...bottom { for x in 60..<62 { dot(x, Double(y), slope: slope) } } }
        // Des notes au-dessus et au-dessous, pour que l'espace ne soit pas vide partout.
        for x in stride(from: 100, to: 800, by: 60) { for y in -14..<(-4) { for k in 0..<8 { dot(x + k, Double(top + y), slope: slope) } } }
    }
}

@Suite("Systèmes")
struct SystemFinderTests {
    @Test("les portées d'un piano vont par deux", arguments: [0.0, 0.007, -0.015])
    func pianoSystems(slope: Double) throws {
        var page = FakePage(paper: 235)
        for top in [150, 400, 650, 900] { page.system(at: top, staves: 2, slope: slope) }
        let bands = SystemFinder.detect(pixels: page.pixels, width: page.width, height: page.height)
        try #require(bands.count == 4)
        for (band, top) in zip(bands, [150.0, 400, 650, 900]) {
            #expect(abs(band.staffTop * 1200 - top) < 4)
            #expect(abs(band.staffBottom * 1200 - (top + 102)) < 4)
        }
        for (a, b) in zip(bands, bands.dropFirst()) {
            #expect(a.bottom == b.top, "les systèmes se touchent : rien ne se perd entre deux")
            #expect(a.bottom > a.staffBottom && b.top < b.staffTop - 14.0 / 1200, "la coupure évite les notes hautes")
        }
    }

    @Test("une ligne seule, un quatuor") func otherStaves() {
        var solo = FakePage(), quartet = FakePage()
        for top in stride(from: 100, to: 1000, by: 120) { solo.system(at: top, staves: 1) }
        for top in [100, 620] { quartet.system(at: top, staves: 4, gap: 90) }
        #expect(SystemFinder.detect(pixels: solo.pixels, width: 900, height: 1200).count == 8)
        #expect(SystemFinder.detect(pixels: quartet.pixels, width: 900, height: 1200).count == 2)
    }

    @Test("une dernière page avec une seule portée") func lastPage() {
        var one = FakePage(), piano = FakePage()
        one.system(at: 120, staves: 1)
        piano.system(at: 120, staves: 2)
        #expect(SystemFinder.detect(pixels: one.pixels, width: 900, height: 1200).count == 1)
        #expect(SystemFinder.detect(pixels: piano.pixels, width: 900, height: 1200).count == 1)
    }

    @Test("ni page blanche ni texte ne passent pour de la musique") func noMusic() {
        #expect(SystemFinder.detect(pixels: FakePage().pixels, width: 900, height: 1200).isEmpty)
        var text = FakePage()
        for y in stride(from: 100, to: 1100, by: 24) { for x in stride(from: 80, to: 820, by: 3) where (x * 7 + y) % 5 != 0 { for k in 0..<10 { text.dot(x, Double(y + k), slope: 0) } } }
        #expect(SystemFinder.detect(pixels: text.pixels, width: 900, height: 1200).isEmpty)
    }

    @Test("la demi-page se coupe entre deux systèmes") func halfCut() {
        let lines: [ClosedRange<Double>] = [0.05...0.2, 0.25...0.4, 0.42...0.58, 0.62...0.78]
        let y = HalfCut.best(current: lines, next: lines)
        #expect(!lines.contains { $0.lowerBound < y && y < $0.upperBound })
        // Pages décalées : c'est la ligne encore à jouer qui doit rester entière.
        let other: [ClosedRange<Double>] = [0.1...0.35, 0.36...0.65, 0.66...0.9]
        let z = HalfCut.best(current: lines, next: other)
        #expect(!lines.contains { $0.lowerBound < z && z < $0.upperBound })
        #expect(HalfCut.best(current: [], next: []) == 0.5)
    }
}

@Suite("Minutage MuseScore")
struct ScoreTimingTests {
    /// Quatre vraies mesures exportées par MuseScore 4 (format lettre), avec une reprise des mesures 2 et 3.
    static let mpos = """
    <?xml version="1.0" encoding="UTF-8"?>
    <score>
      <elements>
        <element id="0" x="15973.4" y="25370.1" sx="29302.3" sy="11718.6" page="0">
          </element>
        <element id="1" x="45275.7" y="25370.1" sx="22130.7" sy="11718.6" page="0">
          </element>
        <element id="2" x="67406.4" y="25370.1" sx="24180.5" sy="11718.6" page="0">
          </element>
        <element id="3" x="8503.93" y="46542.6" sx="105392" sy="11718.6" page="1">
          </element>
        </elements>
      <events>
        <event elid="0" position="0"/>
        <event elid="1" position="2000"/>
        <event elid="2" position="4000"/>
        <event elid="1" position="6000"/>
        <event elid="2" position="8000"/>
        <event elid="3" position="10000"/>
        </events>
      </score>
    """
    let letter = [PageGeometry.Size(width: 612, height: 792), PageGeometry.Size(width: 612, height: 792)]

    @Test("les mesures tombent au bon endroit") func places() throws {
        let t = try #require(ScoreTiming(mpos: Self.mpos, pages: letter))
        #expect(t.boxes.count == 4 && t.events.count == 6)
        // Vérifié à l'œil sur le PDF : la première mesure commence à 80 points du bord.
        #expect(abs(t.boxes[0].rect.x * 612 - 79.9) < 0.2)
        #expect(abs(t.boxes[0].rect.y * 792 - 126.9) < 0.2)
        #expect(abs((t.boxes[3].rect.x + t.boxes[3].rect.width) * 612 - 569.5) < 0.2)
    }

    @Test("les reprises sont jouées deux fois") func repeats() throws {
        let t = try #require(ScoreTiming(mpos: Self.mpos, pages: letter))
        #expect(stride(from: 1.0, to: 12, by: 2).map { t.events[t.event(at: $0)!].box } == [0, 1, 2, 1, 2, 3])
        #expect(t.end == 12 && t.event(at: 12) == nil && t.event(at: -1) == nil)
        #expect(t.progress(at: 5, in: 2) == 0.5)
        #expect(t.time(of: 1, near: 0) == 2)
        #expect(t.time(of: 1, near: 9) == 6, "on reste dans la reprise en cours")
        #expect(t.line(around: 1) == 0...6)
        #expect(t.line(around: 4) == 6...10)
    }

    @Test("toucher une mesure") func touching() throws {
        let t = try #require(ScoreTiming(mpos: Self.mpos, pages: letter))
        #expect(t.box(page: 0, x: 0.2, y: 0.18) == 0)
        #expect(t.box(page: 0, x: 0.2, y: 0.8) == nil)
        #expect(t.box(page: 1, x: 0.5, y: 0.31) == 3)
    }

    @Test("autre résolution d'export, fichier abîmé, aller-retour") func robustness() throws {
        let t = try #require(ScoreTiming(mpos: Self.mpos, pages: letter))
        // 600 points par pouce : toutes les valeurs doublent, le résultat ne bouge pas.
        let doubled = Self.mpos.split(separator: "\"", omittingEmptySubsequences: false).map { part -> String in
            part.contains(".") && Double(part) != nil && part != "1.0" ? "\(Double(part)! * 2)" : String(part)
        }.joined(separator: "\"").replacingOccurrences(of: "sx=\"105392\"", with: "sx=\"210784\"")
        let big = try #require(ScoreTiming(mpos: doubled, pages: letter))
        #expect(zip(big.boxes, t.boxes).allSatisfy { abs($0.rect.x - $1.rect.x) < 0.001 && abs($0.rect.y - $1.rect.y) < 0.001 })
        #expect(ScoreTiming(mpos: "n'importe quoi", pages: letter) == nil)
        #expect(ScoreTiming(mpos: Self.mpos, pages: [letter[0]]) == nil, "une page manque")
        #expect(try JSONDecoder.volti.decode(ScoreTiming.self, from: JSONEncoder.volti.encode(t)) == t)
    }
}

@Suite("Temps de travail")
struct PracticeTests {
    let calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Paris")!; return c }()
    func day(_ s: String) -> Date { let p = s.split(separator: "-").map { Int($0)! }; return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 15))! }

    @Test("jours, série et morceaux") func summary() {
        let a = UUID(), b = UUID()
        let data = [a: ["2026-12-26": 600.0, "2026-12-25": 300, "2026-12-01": 9000], b: ["2026-12-25": 1200, "2026-12-24": 90, "2026-12-22": 500]]
        let s = PracticeSummary(practice: data, today: day("2026-12-26"), length: 7, calendar: calendar)
        #expect(s.days.map(\.seconds) == [0, 0, 500, 0, 90, 1500, 600])
        #expect(s.today == 600 && s.streak == 3)
        #expect(s.pieces.map(\.score) == [b, a])
        #expect(s.pieces.map(\.seconds) == [1790, 900], "le 1er décembre est hors de la période")
    }

    @Test("la série tient tant que la journée n'est pas finie") func streak() {
        let a = UUID()
        func streak(_ days: [String: Double]) -> Int { PracticeSummary(practice: [a: days], today: day("2026-03-30"), length: 7, calendar: calendar).streak }
        #expect(streak(["2026-03-29": 100, "2026-03-28": 100]) == 2, "le changement d'heure ne casse rien")
        #expect(streak(["2026-03-28": 100]) == 0)
        #expect(streak(["2026-03-30": 30, "2026-03-29": 100]) == 1, "trente secondes ne comptent pas")
        #expect(streak([:]) == 0)
    }
}
