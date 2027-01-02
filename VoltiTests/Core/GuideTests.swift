import Foundation
import Testing
@testable import Volti

@Suite("Barres de mesure")
struct BarTests {
    /// Un système avec ses barres, une clé, des noires et des croches à longue queue.
    func page(bars: [Int], staves: Int, slope: Double = 0) -> FakePage {
        var p = FakePage()
        for top in [150, 450, 750] {
            p.system(at: top, staves: staves, slope: slope)
            let bottom = top + (staves - 1) * 70 + 32
            for x in bars { for y in top...bottom { for k in 0..<2 { p.dot(x + k, Double(y), slope: slope) } } }
            for s in 0..<staves {
                let y0 = top + s * 70
                // Un chiffrage épais dans chaque portée, et des queues de notes qui sortent de la portée ou s'arrêtent avant.
                for y in y0...(y0 + 32) { for k in 0..<4 { p.dot(100 + k, Double(y), slope: slope) } }
                for x in stride(from: 140, to: 820, by: 47) where bars.allSatisfy({ abs($0 - x) > 14 }) {
                    for y in (y0 - 12)...(y0 + 20) { p.dot(x, Double(y), slope: slope) }
                    for y in (y0 + 16)...(y0 + 23) { for k in -8..<0 { p.dot(x + k, Double(y), slope: slope) } }
                }
            }
        }
        return p
    }

    @Test("piano et voix seule, page droite ou de travers", arguments: [1, 2], [0.0, 0.01])
    func found(staves: Int, slope: Double) throws {
        let p = page(bars: [260, 430, 630, 838], staves: staves, slope: slope)
        let bands = SystemFinder.detect(pixels: p.pixels, width: p.width, height: p.height)
        try #require(bands.count == 3)
        for band in bands {
            try #require(band.bars.count == 5, "\(band.bars.map { $0 * 900 })")
            for (found, real) in zip(band.bars, [60.0, 260, 430, 630, 840]) { #expect(abs(found * 900 - real) < 4) }
        }
    }

    @Test("barres de reprise", arguments: [1, 2]) func repeatSigns(staves: Int) throws {
        var p = page(bars: [260, 430, 640, 838], staves: staves)
        // Le gros trait de chaque reprise.
        for (x, top) in [(260, 150), (640, 450)] { for y in top...(top + (staves - 1) * 70 + 32) { for k in 0..<4 { p.dot(x + k - 1, Double(y), slope: 0) } } }
        for s in 0..<staves { for row in [12, 20] { for dy in -1...1 { for dx in -1...1 {
            p.dot(268 + dx, Double(150 + s * 70 + row + dy), slope: 0)
            p.dot(632 + dx, Double(450 + s * 70 + row + dy), slope: 0)
        } } } }
        let bands = SystemFinder.detect(pixels: p.pixels, width: p.width, height: p.height)
        try #require(bands.count == 3 && bands[0].bars.count == 5)
        #expect(bands.map(\.opens) == [[1], [], []] && bands.map(\.closes) == [[], [2], []])
    }

    @Test("crochets de 1re et 2e fois", arguments: [1, 2]) func endings(staves: Int) throws {
        var p = page(bars: [260, 430, 640, 838], staves: staves)
        // Deuxième ligne : 1re fois sur les mesures 2 et 3, 2e fois sur la 4e, au-dessus des notes.
        for (a, b) in [(262, 636), (644, 830)] {
            for x in a...b { p.dot(x, 418, slope: 0) }
            for y in 418...428 { p.dot(a, Double(y), slope: 0) }
        }
        let bands = SystemFinder.detect(pixels: p.pixels, width: p.width, height: p.height)
        try #require(bands.count == 3)
        #expect(bands.map(\.voltas) == [[], [1, 2, 3], []] && bands.map(\.brackets) == [[], [1, 3], []])
    }

    @Test("une double barre ne compte qu'une fois") func double() throws {
        let p = page(bars: [300, 306, 560, 838], staves: 2)
        let bands = SystemFinder.detect(pixels: p.pixels, width: p.width, height: p.height)
        #expect(bands.map(\.bars.count) == [4, 4, 4])
    }
}

@Suite("Analyse gardée")
struct AnalysesTests {
    @Test("ce qui est trouvé est relu tel quel, et rien ne casse sans fichier") func notebook() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let book = Analyses(pdf: URL(fileURLWithPath: "/x/abc.pdf"), clean: 1, folder: folder)
        #expect(book.load().isEmpty)
        let band = SystemBand(top: 0.1, bottom: 0.3, staffTop: 0.15, staffBottom: 0.25, bars: [0.1, 0.5, 0.9], opens: [0], closes: [1], voltas: [1], brackets: [1])
        book.save(["3-90": [band], "4-0": []])
        #expect(book.load() == ["3-90": [band], "4-0": []])
        #expect(Analyses(pdf: URL(fileURLWithPath: "/x/abc.pdf"), clean: 2, folder: folder).load().isEmpty, "un scan nettoyé autrement se relit")
    }

    @Test("la page la plus proche d'abord, les lointaines attendent") func order() {
        #expect(Analyses.next(among: [0, 9, 12, 400], near: 10, reach: 24) == 9)
        #expect(Analyses.next(among: [0, 400], near: 300, reach: 24) == nil)
        #expect(Analyses.next(among: [], near: 0, reach: 24) == nil)
    }
}

@Suite("Suivi au métronome")
struct TempoGuideTests {
    let page = UUID()
    func step(_ x: Double, _ y: Double = 0.1, beats: Double = 4) -> TempoGuide.Step { .init(page: page, rect: CropRect(x: x, y: y, width: 0.2, height: 0.1), beats: beats) }

    @Test("décompte, puis mesure après mesure") func moments() throws {
        let g = try #require(TempoGuide(steps: [step(0, beats: 1), step(0.2), step(0.4)], countIn: 4))
        #expect(g.moment(at: 0) == .counting(4) && g.moment(at: 0.5) == .counting(4) && g.moment(at: 3.2) == .counting(1))
        #expect(g.moment(at: 4) == .playing(step: 0, progress: 0))
        #expect(g.moment(at: 5) == .playing(step: 1, progress: 0), "la levée ne dure qu'un temps")
        #expect(g.moment(at: 11) == .playing(step: 2, progress: 0.5))
        #expect(g.moment(at: 13) == .done)
        #expect(TempoGuide(steps: [], countIn: 0) == nil)
    }

    @Test("reprendre ailleurs tombe sur un premier temps") func jumping() throws {
        var g = try #require(TempoGuide(steps: (0..<6).map { step(Double($0) / 6) }, countIn: 0))
        g.jump(to: 1, at: 9.3, beatsPerBar: 4)
        #expect(g.moment(at: 9.3) == .counting(3))
        #expect(g.moment(at: 12) == .playing(step: 1, progress: 0))
        g.jump(to: 4, at: 12, beatsPerBar: 4)
        #expect(g.moment(at: 12) == .playing(step: 4, progress: 0))
    }

    @Test("la ligne en boucle") func looping() throws {
        var g = try #require(TempoGuide(steps: [step(0), step(0.2), step(0.4), step(0, 0.3), step(0.2, 0.3)], countIn: 0))
        g.toggleLoop(around: 1, at: 6)
        #expect(g.loop == 0...2)
        #expect(g.moment(at: 6) == .playing(step: 1, progress: 0.5), "rien ne saute")
        #expect(g.moment(at: 12) == .playing(step: 0, progress: 0) && g.moment(at: 25) == .playing(step: 0, progress: 0.25))
        g.toggleLoop(around: 2, at: 22)
        #expect(g.loop == nil && g.moment(at: 24) == .playing(step: 3, progress: 0))
    }

    @Test("les pages analysées plus tard s'ajoutent sans rien déplacer") func growing() throws {
        let known = [step(0, 0.5), step(0.2, 0.5)]
        let g = try #require(TempoGuide(steps: known, first: 1, countIn: 4))
        let more = try #require(g.moved(to: [step(0), step(0.2)] + known + [step(0, 0.8)]))
        #expect(more.moment(at: 4) == .playing(step: 3, progress: 0) && more.moment(at: 8) == .playing(step: 4, progress: 0))
        #expect(g.moved(to: [step(0.9)]) == nil)
    }

    @Test("les cadres, avec un compte corrigé à la main") func measures() {
        func band(_ top: Double, _ bars: [Double]) -> SystemBand { SystemBand(top: top, bottom: top + 0.2, staffTop: top + 0.05, staffBottom: top + 0.15, bars: bars) }
        let bands = [band(0.1, [0.1, 0.5, 0.9]), band(0.4, []), band(0.7, [0.1, 0.3, 0.6, 0.9])]
        #expect(TempoGuide.measures(in: bands).count == 2 + 3 + 3, "une ligne illisible prend le nombre habituel")
        #expect(TempoGuide.measures(in: bands, count: 5).count == 5, "le compte donné l'emporte sur l'estimation")
        #expect(TempoGuide.measures(in: [bands[0], bands[2]], count: 5) == TempoGuide.measures(in: [bands[0], bands[2]]), "autant que trouvé : rien ne change")
        let ten = TempoGuide.measures(in: bands, count: 10)
        #expect(ten.count == 10 && ten.filter { $0.y < 0.3 }.count == 4)
        #expect(abs(ten[1].x - 0.3) < 0.001)
        #expect(TempoGuide.measures(in: []).isEmpty)
    }

    @Test("reprises trouvées dans le PDF") func repeats() {
        func order(_ n: Int, _ opens: Set<Int>, _ closes: Set<Int>, voltas: Set<Int> = [], brackets: Set<Int> = []) -> [Int] {
            TempoGuide.order(count: n, signs: .init(opens: opens, closes: closes, voltas: voltas, brackets: brackets))
        }
        #expect(order(5, [1], [2]) == [0, 1, 2, 1, 2, 3, 4])
        #expect(order(4, [], [1, 3]) == [0, 1, 0, 1, 2, 3, 2, 3], "sans barre d'ouverture, on repart du début de la section")
        #expect(order(2, [0], []) == [0, 1] && order(0, [], []).isEmpty)
        // 1re fois sur deux mesures, 2e fois sur une.
        #expect(order(6, [1], [4], voltas: [3, 4, 5], brackets: [3, 5]) == [0, 1, 2, 3, 4, 1, 2, 5])
        #expect(order(3, [], [1, 2], voltas: [1, 2], brackets: [1, 2]) == [0, 1, 0, 2], "une 2e fois qui finit aussi par une reprise ne boucle pas sur elle-même")
        let a = SystemBand(top: 0, bottom: 0.2, staffTop: 0.05, staffBottom: 0.15, bars: [0.1, 0.5, 0.9], opens: [1])
        let b = SystemBand(top: 0.2, bottom: 0.4, staffTop: 0.25, staffBottom: 0.35, bars: [0.1, 0.3, 0.6, 0.9], closes: [2], voltas: [2], brackets: [2])
        #expect(TempoGuide.signs(in: [a, b]) == .init(opens: [1], closes: [4], voltas: [4], brackets: [4]))
        #expect(TempoGuide.signs(in: [a, b], count: 7) == .init())
    }

    @Test("depuis MuseScore : reprises et levée") func museScore() throws {
        var t = try #require(ScoreTiming(mpos: ScoreTimingTests.mpos, pages: [.init(width: 612, height: 792), .init(width: 612, height: 792)]))
        t.events = [.init(time: 0, box: 0), .init(time: 0.5, box: 1), .init(time: 2.5, box: 2), .init(time: 4.7, box: 1), .init(time: 6.7, box: 3)]
        t.end = 8.7
        let ids = [UUID(), UUID()]
        let steps = TempoGuide.steps(from: t, beatsPerBar: 4) { ids[$0] }
        #expect(steps.map(\.beats) == [1, 4, 4, 4, 4])
        #expect(steps.map(\.page) == [ids[0], ids[0], ids[0], ids[0], ids[1]])
        #expect(TempoGuide.steps(from: t, beatsPerBar: 4) { $0 == 0 ? ids[0] : nil }.count == 4)
    }

    @Test("le métronome compte les temps même si la mesure change") func position() {
        var s = ClickScheduler(beat: Beat(bpm: 60, beatsPerBar: 4, subdivision: 2), sampleRate: 1000)
        for _ in 0..<2250 { _ = s.step() }
        #expect(abs(s.position - 2.25) < 0.01)
        s.change(to: Beat(bpm: 120, beatsPerBar: 4, subdivision: 2))
        #expect(abs(s.position - 2.25) < 0.01, "le tempo change, pas l'endroit")
        s.change(to: Beat(bpm: 120, beatsPerBar: 3))
        for _ in 0..<2000 { _ = s.step() }
        #expect(s.position > 5.9 && s.position < 7)
    }
}

@Suite("Sommaires et index")
struct IndexTests {
    @Test("tableur avec titres de colonnes") func headed() {
        let csv = "\u{FEFF}Title;Composer;Start Page;End Page\r\n\"Blue; Moon\";Rodgers;12;13\r\nAutumn Leaves;Kosma;14;\r\nSans page;;;\r\n"
        #expect(IndexFile.read(csv) == [.init(title: "Blue; Moon", page: 12, endPage: 13), .init(title: "Autumn Leaves", page: 14)])
    }

    @Test("sans titres, dans un autre ordre, ou en simple texte") func plain() {
        #expect(IndexFile.read("12,Aria\n15,\"Il a dit \"\"oui\"\"\"\n") == [.init(title: "Aria", page: 12), .init(title: "Il a dit \"oui\"", page: 15)])
        #expect(IndexFile.read("Titre\tPage\nPrélude n° 1\t3") == [.init(title: "Prélude n° 1", page: 3)])
        #expect(IndexFile.read("Autumn Leaves ....... 23\nBlack Orpheus 25\n\nsans numéro") == [.init(title: "Autumn Leaves", page: 23), .init(title: "Black Orpheus", page: 25)])
        #expect(IndexFile.read("").isEmpty && IndexFile.read("rien\ndu tout").isEmpty)
    }

    @Test("les signets s'arrêtent où commence le suivant") func bookmarks() {
        var s = Score(title: "Recueil", file: FileRef(hash: "a", ext: "pdf", size: 1))
        s.reconcilePages(pdfPageCount: 10)
        let list = [IndexEntry(title: "B", page: 5), IndexEntry(title: "A", page: 1), IndexEntry(title: "C", page: 5), IndexEntry(title: "Hors du PDF", page: 40)]
        #expect(s.addBookmarks(list, offset: 2) == 3)
        #expect(s.bookmarks.map(\.title) == ["A", "B", "C"])
        #expect(s.bookmarks.map { s.range(of: $0)! } == [2...5, 6...9, 6...9])
        #expect(s.addBookmarks(list, offset: 2) == 0, "recommencer ne crée pas de doublons")
    }
}

@Suite("MIDI")
struct MIDITests {
    @Test("appuis reconnus, relâchements ignorés") func parsing() {
        #expect(MIDIMessage(word: 0x2090_3C40) == .note(60) && MIDIMessage(word: 0x2090_3C00) == nil)
        #expect(MIDIMessage(word: 0x20B3_407F) == .control(64) && MIDIMessage(word: 0x20B3_4000) == nil)
        #expect(MIDIMessage(word: 0x20C0_0500) == .program(5))
        #expect(MIDIMessage(word: 0x1090_3C40) == nil && MIDIMessage(word: 0x2080_3C40) == nil)
    }

    @Test("clés et envoi") func keys() {
        for m in [MIDIMessage.note(60), .control(64), .program(0)] { #expect(MIDIMessage(key: m.key) == m) }
        #expect(MIDIMessage(key: "cc200") == nil && MIDIMessage(key: "x1") == nil && MIDIMessage(key: "") == nil)
        #expect(MIDIMessage(word: MIDIMessage.programChange(12, channel: 3)) == .program(11))
        #expect(MIDIMessage.programChange(1, channel: 16) == 0x20CF_0000)
        #expect(MIDIMessage.note(60).label == "do3")
    }
}

@Suite("iPad reliés et tampons")
struct LinkTests {
    @Test("même page, ou page d'après sur deux iPad côte à côte") func cues() throws {
        var s = Score(title: "A", file: FileRef(hash: "h", ext: "pdf", size: 1))
        s.reconcilePages(pdfPageCount: 3)
        var cue = PageCue(score: s.id, hash: "h", title: "A", composer: "", page: s.pages[1].id, source: 1, index: 1, half: true)
        #expect(cue.target(in: s.pages) == ReadingPosition(page: 1, half: true))
        // Même PDF importé séparément : les pages n'ont pas les mêmes identifiants.
        var other = Score(title: "A", file: s.file)
        other.reconcilePages(pdfPageCount: 3)
        #expect(cue.target(in: other.pages)?.page == 1)
        cue.isSpread = true
        #expect(cue.target(in: s.pages) == ReadingPosition(page: 2))
        cue.page = s.pages[2].id
        #expect(cue.target(in: s.pages) == nil && cue.target(in: []) == nil)
        for m in [LinkMessage.cue(cue), .need(s.id)] { #expect(try JSONDecoder.volti.decode(LinkMessage.self, from: JSONEncoder.volti.encode(m)) == m) }
    }

    @Test("un dessin devient une ligne de texte, et inversement") func traces() throws {
        let circle = (0...60).map { i in TraceShape.Point(x: 100 + 50 * cos(Double(i) / 60 * 2 * .pi), y: 40 + 20 * sin(Double(i) / 60 * 2 * .pi)) }
        let shape = try #require(TraceShape(strokes: [circle, [.init(x: 100, y: 40)]], width: 4))
        #expect(shape.width == 0.04 && shape.strokes.count == 2 && shape.strokes[0].allSatisfy { abs($0.x) <= 0.5 && abs($0.y) <= 0.21 })
        let back = try #require(TraceShape(key: shape.key))
        #expect(back.strokes[0].count == shape.strokes[0].count && abs(back.strokes[0][5].x - shape.strokes[0][5].x) < 0.001)
        #expect(TraceShape(key: "crescendo") == nil && TraceShape(key: "trace|0.1|") == nil && TraceShape(key: "trace|0.1|9,9") == nil && TraceShape(strokes: [], width: 1) == nil)
    }
}
