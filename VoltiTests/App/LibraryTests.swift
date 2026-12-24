import AVFoundation
import PDFKit
import PencilKit
import Testing
import UIKit
@testable import Volti

@MainActor @Suite("Bibliothèque", .serialized)
struct LibraryTests {
    func library(_ root: URL? = nil) throws -> Library { try Library(root: root ?? Fixture.folder()) }

    @Test("importer, retrouver, éviter les doublons") func importing() async throws {
        let library = try library()
        let importer = Importer(library: library)
        let pdf = try Fixture.pdf(pages: 2)
        let id = try #require(try await importer.add(pdf, name: "Satie - Gymnopédie n° 1.pdf"))
        let score = try #require(library.scores[id])
        #expect(score.title == "Gymnopédie n° 1" && score.composer == "Satie")
        #expect(score.pages.count == 2 && score.sourceCount == 2 && library.isAvailable(score))
        #expect(try await importer.add(pdf, name: "Autre nom.pdf") == nil, "même contenu : pas de doublon")
        #expect(library.scores.count == 1)
    }

    @Test("messages clairs pour les fichiers impossibles") func badFiles() async throws {
        let library = try library(), importer = Importer(library: library)
        let folder = try Fixture.folder()
        let text = folder.appendingPathComponent("notes.txt"), fake = folder.appendingPathComponent("faux.pdf"), score = folder.appendingPathComponent("air.mscz")
        for f in [text, fake, score] { try Data("bonjour".utf8).write(to: f) }
        let summary = await importer.add([text, fake, score])
        #expect(summary.added.isEmpty && summary.problems.count == 3)
        #expect(summary.problems[2].contains("MuseScore"))
    }

    @Test("PDF protégé par mot de passe") func locked() async throws {
        let url = try Fixture.folder().appendingPathComponent("secret.pdf")
        let document = try #require(PDFDocument(url: try Fixture.pdf()))
        #expect(document.write(to: url, withOptions: [.userPasswordOption: "secret", .ownerPasswordOption: "secret"]))
        let summary = await Importer(library: try library()).add([url])
        #expect(summary.problems.first?.contains("mot de passe") == true)
    }

    @Test("les notes faites dans une autre app restent visibles") func burnedNotes() async throws {
        let url = try Fixture.pdf()
        let document = try #require(PDFDocument(url: url)), page = try #require(document.page(at: 0))
        let note = PDFAnnotation(bounds: CGRect(x: 200, y: 100, width: 60, height: 60), forType: .square, withProperties: nil)
        note.interiorColor = .black
        note.color = .black
        page.addAnnotation(note)
        let annotated = try Fixture.folder().appendingPathComponent("annote.pdf")
        #expect(document.write(to: annotated))
        let library = try library()
        let id = try #require(try await Importer(library: library).add(annotated))
        let saved = try #require(library.scores[id])
        let opened = try #require(ScoreDocument(url: library.blobs.url(saved.file)))
        let image = try #require(await opened.render(.init(source: 0, rotation: 0, region: .full, pixelWidth: 300, paper: .white)))
        #expect(try Fixture.luminance(image, 230 / 300, 270 / 400) < 0.3)
    }

    @Test("des photos deviennent une partition") func photos() async throws {
        let library = try library()
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1200)).image { c in UIColor.white.setFill(); c.fill(CGRect(x: 0, y: 0, width: 900, height: 1200)) }
        let id = try #require(try await Importer(library: library).add(images: [picture, picture], title: "Scan"))
        #expect(library.scores[id]?.pages.count == 2)
    }

    @Test("tout est encore là après un redémarrage") func persistence() async throws {
        let root = try Fixture.folder()
        let first = try library(root)
        let id = try #require(try await Importer(library: first).add(try Fixture.pdf(), name: "Étude.pdf"))
        first.update(id) { $0.tags = ["examen"]; $0.rating = 5 }
        let layer = try #require(first.scores[id]).layers[0].id, page = try #require(first.scores[id]).pages[0].id
        first.save(LayerContent(stamps: [Stamp(kind: .text("3"), x: 10, y: 10, size: 12)]), score: id, page: page, layer: layer)
        let list = Setlist(title: "Concert", entries: [SetlistEntry(score: id)])
        first.save(list)
        first.remember(ReadingPosition(page: 0), in: id)
        first.saveLocalNow()

        let second = try library(root)
        #expect(second.scores[id] == first.scores[id] && second.setlists[list.id]?.title == "Concert")
        #expect(second.layerContent(score: id, page: page, layer: layer).stamps.count == 1)
        #expect(second.local[id] != nil)
        second.delete(scores: [id])
        #expect(second.setlists[list.id]?.entries.isEmpty == true)
        #expect(!second.hasAnnotations(id))
        #expect(try library(root).scores.isEmpty)
    }

    @Test("recherche et tri") func search() async throws {
        let library = try library()
        let file = FileRef(hash: String(repeating: "0", count: 64), ext: "pdf", size: 1)
        for (title, composer, tag) in [("Clair de lune", "Debussy", "piano"), ("L'Été", "Vivaldi", "violon"), ("Étude n° 3", "Chopin", "piano")] {
            var s = Score(title: title, composer: composer, file: file)
            s.tags = [tag]
            library.save(s)
        }
        func titles(_ f: LibraryFilter = .all, _ t: String = "", _ s: LibrarySort = .title) -> [String] { library.find(f, text: t, sort: s).map(\.title) }
        #expect(titles() == ["Clair de lune", "L'Été", "Étude n° 3"])
        #expect(titles(.all, "ete") == ["L'Été"])
        #expect(titles(.all, "piano chopin") == ["Étude n° 3"])
        #expect(titles(.tag("piano"), "", .composer) == ["Étude n° 3", "Clair de lune"])
        #expect(library.composers.map(\.name) == ["Chopin", "Debussy", "Vivaldi"])
    }

    @Test("dupliquer emporte les annotations") func duplicate() async throws {
        let library = try library()
        let id = try #require(try await Importer(library: library).add(try Fixture.pdf()))
        let s = try #require(library.scores[id])
        library.save(LayerContent(stamps: [Stamp(kind: .text("1"), x: 1, y: 1, size: 9)]), score: id, page: s.pages[0].id, layer: s.layers[0].id)
        let copy = try #require(library.duplicate(id))
        #expect(copy.id != id && copy.title.hasSuffix("(copie)"))
        #expect(library.layerContent(score: copy.id, page: s.pages[0].id, layer: s.layers[0].id).stamps.count == 1)
    }

    @Test("sauvegarder puis restaurer sur un iPad neuf") func backup() async throws {
        let library = try library()
        let id = try #require(try await Importer(library: library).add(try Fixture.pdf(pages: 3), name: "Sonate.pdf"))
        let s = try #require(library.scores[id])
        library.save(LayerContent(stamps: [Stamp(kind: .text("2"), x: 1, y: 1, size: 9)]), score: id, page: s.pages[1].id, layer: s.layers[0].id)
        let archive = try await Backup(library: library).create()
        let fresh = try self.library()
        #expect(try await Backup(library: fresh).restore(from: archive) == 1)
        #expect(fresh.scores[id] == s && fresh.isAvailable(s))
        #expect(fresh.layerContent(score: id, page: s.pages[1].id, layer: s.layers[0].id).stamps.count == 1)
        await #expect(throws: Backup.Failure.self) { try await Backup(library: fresh).restore(from: try Fixture.pdf()) }
    }

    @Test("le PDF partagé contient les annotations") func export() async throws {
        let library = try library()
        let id = try #require(try await Importer(library: library).add(try Fixture.pdf(pages: 2), name: "Air: \"test\"/1.pdf"))
        let s = try #require(library.scores[id])
        let ink = PKDrawing(strokes: [Fixture.stroke(from: CGPoint(x: 150, y: 200), to: CGPoint(x: 250, y: 200))]).dataRepresentation()
        library.save(LayerContent(ink: ink, stamps: [Stamp(kind: .shape("star"), x: 225, y: 100, size: 60, color: "1A1D24")]), score: id, page: s.pages[0].id, layer: s.layers[0].id)
        let url = try await Exporter(library: library).annotated(try #require(library.scores[id]))
        #expect(!url.lastPathComponent.contains("/") && !url.lastPathComponent.contains("\""))
        let document = try #require(ScoreDocument(url: url))
        #expect(document.pageCount == 2 && document.size(of: PageRef(source: 0)) == CGSize(width: 300, height: 400))
        let image = try #require(await document.render(.init(source: 0, rotation: 0, region: .full, pixelWidth: 600, paper: .white)))
        #expect(try Fixture.luminance(image, 0.1, 0.07) < 0.1, "la page d'origine est à l'endroit")
        #expect(try Fixture.luminance(image, 0.75, 0.25) < 0.3, "l'étoile est à sa place")
        #expect(try Fixture.luminance(image, 0.66, 0.5) < 0.5, "le trait est à sa place")
    }
}

@MainActor @Suite("Lecteur", .serialized)
struct ReaderTests {
    func app() throws -> AppModel {
        let name = "volti.test." + UUID().uuidString
        return try AppModel(root: Fixture.folder(), defaults: try #require(UserDefaults(suiteName: name)))
    }

    func add(_ app: AppModel, pages: Int, name: String) async throws -> Score {
        // Des PDF différents, sinon le deuxième serait un doublon.
        let url = try Fixture.pdf(pages: pages, cropOffset: CGFloat(name.count))
        let id = try #require(try await Importer(library: app.library).add(url, name: name))
        return try #require(app.library.scores[id])
    }

    @Test("une setlist s'enchaîne, pause comprise, dans les deux sens") func setlist() async throws {
        let app = try app()
        let a = try await add(app, pages: 2, name: "A.pdf"), b = try await add(app, pages: 1, name: "Bb.pdf")
        let list = Setlist(title: "Concert", entries: [SetlistEntry(score: a.id), SetlistEntry(score: nil, note: "Saluer"), SetlistEntry(score: b.id)])
        app.library.save(list)
        app.play(list)
        let reader = try #require(app.reader)
        #expect(reader.title == "A" && reader.pages.count == 2)
        #expect(reader.turn(1) && reader.position.page == 1)
        #expect(reader.turn(1) && reader.title == "Saluer")
        #expect(reader.turn(1) && reader.title == "Bb")
        #expect(!reader.turn(1), "fin de la setlist")
        #expect(reader.turn(-1) && reader.turn(-1) && reader.title == "A" && reader.position.page == 1, "en arrière, on arrive à la dernière page")
        reader.close()
        #expect(app.reader == nil)
    }

    @Test("on reprend où l'on s'était arrêté") func resume() async throws {
        let app = try app()
        let s = try await add(app, pages: 5, name: "Longue.pdf")
        app.open(s)
        app.reader?.go(toPage: 3)
        app.reader?.close()
        app.open(s)
        #expect(app.reader?.position.page == 3)
    }

    @Test("un renvoi saute, puis on peut revenir") func links() async throws {
        let app = try app()
        let s = try await add(app, pages: 4, name: "Reprise.pdf")
        let link = JumpLink(page: s.pages[3].id, x: 0.9, y: 0.9, target: s.pages[1].id)
        app.library.update(s.id) { $0.links = [link] }
        app.open(s)
        let reader = try #require(app.reader)
        reader.go(toPage: 3)
        reader.openLink(link.id)
        #expect(reader.position.page == 1 && reader.returnPage == s.pages[3].id)
        reader.comeBack()
        #expect(reader.position.page == 3 && reader.returnPage == nil)
    }

    /// Une page affichée, stylet prêt, avec un trait déjà enregistré.
    func writing(_ app: AppModel) async throws -> (view: PageView, desk: InkDesk, page: UUID, layer: UUID, display: PageDisplay) {
        let s = try await add(app, pages: 1, name: "Écrire.pdf")
        let document = try #require(ScoreDocument(url: app.library.blobs.url(s.file)))
        let desk = InkDesk(score: s.id, library: app.library), page = s.pages[0], layer = s.layers[0].id
        desk.saveInk(PKDrawing(strokes: [Fixture.stroke(from: CGPoint(x: 50, y: 200), to: CGPoint(x: 250, y: 200))]), page: page.id, layer: layer)
        let view = PageView(images: PageImages(document: document), desk: desk)
        view.frame = CGRect(x: 0, y: 0, width: 600, height: 800)
        let display = PageDisplay(page: page, size: document.size(of: page), crop: nil, paper: .white, layers: [layer], active: layer, links: [], inkRevision: 0)
        view.show(display)
        view.attachCanvas()
        return (view, desk, page.id, layer, display)
    }

    func strokes(_ desk: InkDesk, _ page: UUID, _ layer: UUID) -> Int { InkRenderer.drawing(desk.content(page: page, layer: layer).ink)?.strokes.count ?? 0 }
    func line(_ y: CGFloat) -> PKStroke { Fixture.stroke(from: CGPoint(x: 50, y: y), to: CGPoint(x: 250, y: y)) }

    @Test("écrire en lisant ajoute aux traits d'avant, sans jamais les cacher") func inkWhileReading() async throws {
        let app = try app()
        let (view, desk, page, layer, _) = try await writing(app)
        let canvas = try #require(view.canvas)
        #expect(canvas.drawing.strokes.isEmpty, "les anciens traits restent portés par l'image")
        canvas.drawing = PKDrawing(strokes: [line(100)])
        view.canvasViewDrawingDidChange(canvas); view.flush()
        #expect(strokes(desk, page, layer) == 2)
        canvas.drawing = PKDrawing(strokes: [line(100), line(120)])
        view.canvasViewDrawingDidChange(canvas); view.flush()
        #expect(strokes(desk, page, layer) == 3, "rien en double")
        // La gomme reçoit tout le dessin.
        view.tool = PKEraserTool(.vector)
        let whole = try #require(view.canvas)
        #expect(whole.drawing.strokes.count == 3)
        whole.drawing = PKDrawing(strokes: [line(120)])
        view.canvasViewDrawingDidChange(whole); view.flush()
        #expect(strokes(desk, page, layer) == 1)
    }

    @Test("un trait venu d'un autre iPad pendant qu'on écrit n'est pas perdu") func inkFromElsewhere() async throws {
        let app = try app()
        let (view, desk, page, layer, _) = try await writing(app)
        let canvas = try #require(view.canvas)
        canvas.drawing = PKDrawing(strokes: [line(100)])
        view.canvasViewDrawingDidChange(canvas); view.flush()
        // L'autre iPad ajoute un trait à ce qu'il connaît (deux traits).
        let there = try #require(InkRenderer.drawing(desk.content(page: page, layer: layer).ink)).strokes + [line(300)]
        canvas.drawing = PKDrawing(strokes: [line(100), line(120)])
        view.canvasViewDrawingDidChange(canvas)
        desk.saveInk(PKDrawing(strokes: there), page: page, layer: layer)
        view.flush()
        #expect(strokes(desk, page, layer) == 4)
        canvas.drawing = PKDrawing(strokes: [line(100), line(120), line(140)])
        view.canvasViewDrawingDidChange(canvas); view.flush()
        #expect(strokes(desk, page, layer) == 5)
    }

    @Test("un signet avec une fin se joue comme un morceau") func bookmark() async throws {
        let app = try app()
        let s = try await add(app, pages: 6, name: "Recueil.pdf")
        let mark = Bookmark(title: "N° 2", page: s.pages[2].id, endPage: s.pages[3].id)
        app.library.update(s.id) { $0.bookmarks = [mark] }
        app.open(try #require(app.library.scores[s.id]), bookmark: mark)
        let reader = try #require(app.reader)
        #expect(reader.title == "N° 2" && reader.pages.map(\.source) == [2, 3])
        #expect(reader.turn(1) && !reader.turn(1))
    }

    @Test("la pédale suit les réglages") func pedal() async throws {
        let app = try app()
        let s = try await add(app, pages: 3, name: "Pedale.pdf")
        app.open(s)
        let reader = try #require(app.reader)
        #expect(reader.keyPressed(0x4F) && reader.position.page == 1)
        #expect(reader.keyPressed(0x4B) && reader.position.page == 0)
        #expect(!reader.keyPressed(0x3A), "une touche inconnue est laissée au système")
        app.preferences.value.pedal[0x3A] = .next
        #expect(reader.keyPressed(0x3A) && reader.position.page == 1)
    }

    @Test("retirer une page pendant la lecture ne perd pas la position") func removePage() async throws {
        let app = try app()
        let s = try await add(app, pages: 4, name: "Pages.pdf")
        app.open(s)
        let reader = try #require(app.reader)
        reader.go(toPage: 2)
        app.library.update(s.id) { $0.pages.remove(at: 0) }
        reader.refreshPages()
        #expect(reader.pages[reader.position.page].id == s.pages[2].id)
    }
}

@MainActor @Suite("Sons", .serialized)
struct SoundTests {
    @Test("le métronome démarre, bat et s'arrête") func metronome() async throws {
        let m = Metronome()
        m.volume = 0
        m.beat = Beat(bpm: 240, beatsPerBar: 3)
        m.start()
        guard m.isRunning else { return } // pas de sortie audio sur cette machine
        var seen = Set<Int>()
        for _ in 0..<150 { if let b = m.current { seen.insert(b) }; try await Task.sleep(for: .milliseconds(10)) }
        m.stop()
        #expect(m.current == nil && !m.isRunning)
        #expect(seen.isSubset(of: [0, 1, 2]))
    }

    @Test("un fichier audio se charge, sa durée est juste") func track() throws {
        let url = try Fixture.folder().appendingPathComponent("la.caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200))
            buffer.frameLength = 88_200
            let data = try #require(buffer.floatChannelData?[0])
            for i in 0..<88_200 { data[i] = sin(Float(i) * 2 * .pi * 440 / 44_100) * 0.2 }
            try file.write(from: buffer)
        }
        #expect(abs(try AudioLength.seconds(of: url) - 2) < 0.01)
        let player = TrackPlayer()
        player.load(AudioTrack(title: "La", file: FileRef(hash: "x", ext: "caf", size: 1), duration: 2), score: UUID(), url: url)
        #expect(player.failure == nil && abs(player.duration - 2) < 0.01)
        player.seek(to: 1.5)
        #expect(player.time == 1.5)
        player.unload()
    }
}

@MainActor @Suite("Dépôt en Wi-Fi, en vrai", .serialized)
struct WiFiDropTests {
    @Test("un PDF envoyé par le réseau arrive entier, un mauvais code est refusé") func upload() async throws {
        let drop = WiFiDrop()
        var got: [(String, Int)] = []
        drop.onFile = { url, name in
            got.append((name, (try? Data(contentsOf: url).count) ?? -1))
            return "Reçu"
        }
        drop.start()
        defer { drop.stop() }
        for _ in 0..<50 where drop.state == .starting { try await Task.sleep(for: .milliseconds(50)) }
        let base = "http://127.0.0.1:\(WiFiDrop.port)"
        let page = try await URLSession.shared.data(from: try #require(URL(string: base + "/")))
        #expect(String(decoding: page.0, as: UTF8.self).contains("Déposer des partitions"))

        func send(_ code: String) async throws -> (Int, String) {
            var c = try #require(URLComponents(string: base + "/depot"))
            c.queryItems = [URLQueryItem(name: "code", value: code), URLQueryItem(name: "nom", value: "Été à Paris.pdf")]
            var r = URLRequest(url: try #require(c.url))
            r.httpMethod = "PUT"
            let (data, response) = try await URLSession.shared.upload(for: r, from: Data(repeating: 7, count: 3_000_000))
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
        }
        let ok = try await send(drop.code)
        #expect(ok.0 == 200 && ok.1 == "Reçu")
        #expect(got.count == 1 && got[0].0 == "Été à Paris.pdf" && got[0].1 == 3_000_000)
        // Refus : le serveur répond puis coupe, sans rien garder.
        let bad = try? await send(drop.code == "0000" ? "1111" : "0000")
        #expect(bad == nil || bad?.0 == 401)
        #expect(got.count == 1)
    }
}
