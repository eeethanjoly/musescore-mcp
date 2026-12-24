import Foundation
import Testing
@testable import Volti

@Suite("Ordre des pages")
struct PageFlowTests {
    func walk(_ flow: PageFlow, from start: ReadingPosition = ReadingPosition(page: 0)) -> [[Int]] {
        var seen = [flow.visiblePages(at: start)]
        var p = start
        while let n = flow.next(after: p), seen.count < 50 { p = n; seen.append(flow.visiblePages(at: p)) }
        return seen
    }

    @Test("une page à la fois") func unePageALaFois() {
        #expect(walk(PageFlow(count: 3, mode: .single)) == [[0], [1], [2]])
    }

    @Test("demi-page : on voit la suivante avant de quitter la courante") func demiPageOnVoitLaSuivanteAvantDeQuitterLaCourante() {
        #expect(walk(PageFlow(count: 3, mode: .half)) == [[0], [0, 1], [1], [1, 2], [2]])
    }

    @Test("demi-page : en arrière, on retombe sur des pages entières") func demiPageEnArriereOnRetombeSurDesPagesEntieres() {
        let flow = PageFlow(count: 3, mode: .half)
        #expect(flow.previous(before: ReadingPosition(page: 1, half: true)) == ReadingPosition(page: 1))
        #expect(flow.previous(before: ReadingPosition(page: 1)) == ReadingPosition(page: 0))
        #expect(flow.previous(before: ReadingPosition(page: 0)) == nil)
    }

    @Test("deux pages, avec ou sans couverture") func deuxPagesAvecOuSansCouverture() {
        #expect(walk(PageFlow(count: 5, mode: .double)) == [[0, 1], [2, 3], [4]])
        #expect(walk(PageFlow(count: 5, mode: .double, coverAlone: true)) == [[0], [1, 2], [3, 4]])
        #expect(walk(PageFlow(count: 4, mode: .double, coverAlone: true)) == [[0], [1, 2], [3]])
    }

    @Test("aller puis revenir ramène au début", arguments: LayoutMode.allCases, [0, 1, 2, 7])
    func allerPuisRevenirRameneAuDebut(mode: LayoutMode, count: Int) {
        for cover in [false, true] {
            let flow = PageFlow(count: count, mode: mode, coverAlone: cover)
            var p = ReadingPosition(page: 0)
            var guardrail = 0
            while let n = flow.next(after: p) { p = n; guardrail += 1; #expect(guardrail < 40) }
            #expect(flow.isLast(p))
            while let n = flow.previous(before: p) { p = n; guardrail += 1; #expect(guardrail < 80) }
            #expect(p == ReadingPosition(page: 0))
        }
    }

    @Test("une position hors limites est ramenée dans la partition") func unePositionHorsLimitesEstRameneeDansLaPartition() {
        let flow = PageFlow(count: 4, mode: .double)
        #expect(flow.normalized(ReadingPosition(page: 99)) == ReadingPosition(page: 2))
        #expect(flow.normalized(ReadingPosition(page: -3)) == ReadingPosition(page: 0))
        #expect(PageFlow(count: 0, mode: .single).visiblePages(at: ReadingPosition(page: 0)).isEmpty)
    }
}

@Suite("Placement à l'écran")
struct GeometryTests {
    @Test("une page A4 tient dans l'écran") func unePageA4TientDansLEcran() {
        let g = PageGeometry(page: .init(width: 595, height: 842), crop: nil, area: .init(width: 1024, height: 1366))
        #expect(g.visible.width <= 1024.001 && g.visible.height <= 1366.001)
        #expect(abs(g.visible.height - 1366) < 0.01 || abs(g.visible.width - 1024) < 0.01)
    }

    @Test("le rognage agrandit et les coordonnées restent justes") func leRognageAgranditEtLesCoordonneesRestentJustes() {
        let page = PageGeometry.Size(width: 600, height: 800)
        let g = PageGeometry(page: page, crop: CropRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), area: .init(width: 600, height: 800))
        #expect(abs(g.scale - 1.25) < 1e-9)
        let p = PageGeometry.Point(x: 300, y: 400)
        let back = g.pagePoint(fromVisible: g.visiblePoint(fromPage: p))
        #expect(abs(back.x - p.x) < 1e-9 && abs(back.y - p.y) < 1e-9)
        let corner = g.visiblePoint(fromPage: .init(x: 60, y: 80))
        #expect(abs(corner.x) < 1e-9 && abs(corner.y) < 1e-9)
    }

    @Test("détection des marges") func detectionDesMarges() throws {
        let w = 200, h = 280
        var px = [UInt8](repeating: 255, count: w * h)
        for y in 40..<240 { for x in 30..<170 where (x + y) % 3 == 0 { px[y * w + x] = 20 } }
        px[5 * w + 5] = 0 // poussière
        let r = try #require(InkBounds.detect(pixels: px, width: w, height: h))
        #expect(abs(r.x - (0.15 - 0.012)) < 0.011)
        #expect(abs(r.y - (40.0 / 280 - 0.012)) < 0.011)
        #expect(abs(r.x + r.width - (0.85 + 0.012)) < 0.011)
    }

    @Test("une page blanche n'est pas rognée") func unePageBlancheNEstPasRognee() {
        #expect(InkBounds.detect(pixels: [UInt8](repeating: 255, count: 10_000), width: 100, height: 100) == nil)
    }
}

@Suite("Fiches")
struct ModelTests {
    let file = FileRef(hash: String(repeating: "a", count: 64), ext: "pdf", size: 10)

    @Test("une fiche minimale venue du PC se lit") func uneFicheMinimaleVenueDuPCSeLit() throws {
        let id = UUID()
        let json = #"{"id":"\#(id.short)","title":"Prélude","file":{"hash":"\#(file.hash)","ext":"pdf","size":10},"addedAt":1766000000000,"inconnu":[1,2]}"#
        let s = try JSONDecoder.volti.decode(Score.self, from: Data(json.utf8))
        #expect(s.id == id && s.title == "Prélude" && s.pages.isEmpty)
        #expect(s.layers.count == 1)
        #expect(s.layers[0].id == Score.defaultLayerID(for: id))
        #expect(Int(s.addedAt.timeIntervalSince1970) == 1_766_000_000)
    }

    @Test("écrire puis relire ne change rien") func ecrirePuisRelireNeChangeRien() throws {
        var s = Score(title: "Gymnopédie", composer: "Satie", file: file)
        s.reconcilePages(pdfPageCount: 3)
        s.beat = Beat(bpm: 66, beatsPerBar: 3)
        s.links = [JumpLink(page: s.pages[2].id, x: 0.8, y: 0.9, target: s.pages[0].id)]
        s.pages[1].crop = CropRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        s.addedAt = Date(timeIntervalSince1970: 1_766_000_000)
        let a = try JSONEncoder.volti.encode(s)
        let b = try JSONDecoder.volti.decode(Score.self, from: a)
        #expect(b == s)
        #expect(try JSONEncoder.volti.encode(b) == a)
    }

    @Test("deux appareils numérotent les pages pareil") func deuxAppareilsNumerotentLesPagesPareil() {
        let id = UUID()
        #expect(Score.originalPages(for: id, count: 5) == Score.originalPages(for: id, count: 5))
        #expect(Set(Score.originalPages(for: id, count: 200).map(\.id)).count == 200)
    }

    @Test("un PDF remplacé garde les pages connues") func unPDFRemplaceGardeLesPagesConnues() {
        var s = Score(title: "T", file: file)
        s.reconcilePages(pdfPageCount: 3)
        let first = s.pages.map(\.id)
        s.pages.remove(at: 1)               // page retirée exprès
        s.bookmarks = [Bookmark(title: "Fin", page: first[2])]
        s.reconcilePages(pdfPageCount: 3)
        #expect(s.pages.map(\.id) == [first[0], first[2]])
        s.reconcilePages(pdfPageCount: 4)   // une page de plus : elle seule est ajoutée
        #expect(s.pages.map(\.source) == [0, 2, 3])
        s.reconcilePages(pdfPageCount: 2)
        #expect(s.pages.map(\.source) == [0])
        #expect(s.bookmarks.isEmpty)
    }

    @Test("un signet couvre ses pages") func unSignetCouvreSesPages() {
        var s = Score(title: "Recueil", file: file)
        s.reconcilePages(pdfPageCount: 10)
        let a = Bookmark(title: "N° 2", page: s.pages[3].id, endPage: s.pages[5].id)
        #expect(s.range(of: a) == 3...5)
        #expect(s.range(of: Bookmark(title: "Suite", page: s.pages[8].id)) == 8...9)
        #expect(s.range(of: Bookmark(title: "Perdu", page: UUID())) == nil)
    }

    @Test("titre deviné", arguments: [
        ("Bach - Prélude en do.pdf", "Prélude en do", "Bach"),
        ("Gymnopédie n°1 - Erik Satie.pdf", "Gymnopédie n°1", "Erik Satie"),
        ("IMSLP12345-PMLP02345-nocturne_op9.pdf", "Nocturne op9", ""),
        ("le_vol_du_bourdon (2).pdf", "Le vol du bourdon", ""),
        ("Saint-Saens – Le Cygne.pdf", "Le Cygne", "Saint-Saens"),
        ("Violon 1 - Mouvement 2.pdf", "Violon 1 - Mouvement 2", ""),
        (".pdf", "Sans titre", ""),
    ])
    func titreDevine(name: String, title: String, composer: String) {
        let g = TitleGuess.from(fileName: name)
        #expect(g.title == title)
        #expect(g.composer == composer)
    }

    @Test("tri sans article ni accent") func triSansArticleNiAccent() {
        let titles = ["L'Hiver", "Étude", "La Mer", "Aria"].sorted { $0.sortKey < $1.sortKey }
        #expect(titles == ["Aria", "Étude", "L'Hiver", "La Mer"])
    }

    @Test("archive de sauvegarde, aller et retour") func archiveDeSauvegardeAllerEtRetour() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var entries: [(path: String, file: URL)] = []
        for (i, size) in [0, 1, 511, 512, 513, 70_000].enumerated() {
            let f = dir.appendingPathComponent("f\(i)")
            try Data((0..<size).map { UInt8($0 % 251) }).write(to: f)
            entries.append((path: "fiches/ink/\(UUID().short)/\(UUID().short)_\(UUID().short)/f\(i).json", file: f))
        }
        let tar = dir.appendingPathComponent("s.tar")
        try Tar.write(entries: entries, to: tar)
        let out = dir.appendingPathComponent("out")
        #expect(try Tar.extract(tar, to: out) == entries.map(\.path))
        for e in entries {
            #expect(try Data(contentsOf: out.appendingPathComponent(e.path)) == Data(contentsOf: e.file))
        }
        try Data("ceci n'est pas une archive".utf8).write(to: tar)
        #expect(throws: Tar.Failure.self) { try Tar.extract(tar, to: out) }
    }
}

@Suite("Gestes du visage")
struct FaceTurnTests {
    @Test("un geste tenu tourne une seule fois") func unGesteTenuTourneUneSeuleFois() {
        var d = FaceTurnDetector()
        var turns: [FaceTurnDetector.Turn] = []
        for i in 0..<120 { // deux secondes de bouche à droite, sans relâcher
            if let t = d.feed(right: 0.8, left: 0.02, at: Double(i) / 60) { turns.append(t) }
        }
        #expect(turns == [.next])
    }

    @Test("il faut revenir au repos avant la tourne suivante") func ilFautRevenirAuReposAvantLaTourneSuivante() {
        var d = FaceTurnDetector()
        var turns: [FaceTurnDetector.Turn] = []
        var t = 0.0
        func hold(_ r: Double, _ l: Double, _ s: Double) {
            for _ in 0..<Int(s * 60) { t += 1.0 / 60; if let x = d.feed(right: r, left: l, at: t) { turns.append(x) } }
        }
        hold(0.8, 0, 0.5); hold(0, 0, 0.5); hold(0.8, 0, 0.5); hold(0, 0, 0.5); hold(0, 0.7, 0.5)
        #expect(turns == [.next, .next, .previous])
    }

    @Test("un tressaillement ou les deux côtés à la fois ne font rien") func unTressaillementOuLesDeuxCotesALaFoisNeFontRien() {
        var d = FaceTurnDetector()
        #expect(d.feed(right: 0.9, left: 0, at: 0) == nil)
        #expect(d.feed(right: 0, left: 0, at: 0.05) == nil)
        for i in 0..<60 { #expect(d.feed(right: 0.8, left: 0.8, at: 1 + Double(i) / 60) == nil) }
    }
}
