import PencilKit
import Testing
import UIKit
@testable import Volti

/// Un PDF de test : un carré noir dans un coin connu, pour vérifier que rien n'est retourné ni décalé.
enum Fixture {
    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("volti-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Page de 300 × 400 points, carré noir de 60 points en haut à gauche (en coordonnées d'affichage).
    static func pdf(pages: Int = 1, rotation: Int = 0, cropOffset: CGFloat = 0) throws -> URL {
        let url = try folder().appendingPathComponent("essai.pdf")
        var box = CGRect(x: 0, y: 0, width: 300 + 2 * cropOffset, height: 400 + 2 * cropOffset)
        let c = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for i in 0..<pages {
            var info: [CFString: Any] = [:]
            if cropOffset > 0 {
                var crop = CGRect(x: cropOffset, y: cropOffset, width: 300, height: 400)
                info[kCGPDFContextCropBox] = Data(bytes: &crop, count: MemoryLayout<CGRect>.size)
            }
            c.beginPDFPage(info as CFDictionary)
            c.setFillColor(gray: 0, alpha: 1)
            c.fill(CGRect(x: cropOffset, y: cropOffset + 340, width: 60, height: 60))
            // Une barre par page, en bas, pour les distinguer.
            c.fill(CGRect(x: cropOffset + 100, y: cropOffset + 20, width: CGFloat(20 * (i + 1)), height: 10))
            c.endPDFPage()
        }
        c.closePDF()
        guard rotation != 0 else { return url }
        let document = try #require(PDFKitDocument(url))
        document.rotate(rotation)
        let turned = url.deletingLastPathComponent().appendingPathComponent("tourne.pdf")
        #expect(document.write(to: turned))
        return turned
    }

    /// Luminosité (0 noir, 1 blanc) d'une image, au point donné en fraction de sa taille.
    static func luminance(_ image: UIImage, _ x: CGFloat, _ y: CGFloat) throws -> CGFloat {
        let cg = try #require(image.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let c = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        c.draw(cg, in: CGRect(x: -x * w, y: -(1 - y) * h, width: w, height: h))
        return (CGFloat(pixel[0]) + CGFloat(pixel[1]) + CGFloat(pixel[2])) / 765
    }

    /// Opacité d'une image transparente au point donné.
    static func alpha(_ image: UIImage, _ x: CGFloat, _ y: CGFloat) throws -> CGFloat {
        let cg = try #require(image.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let c = try #require(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        c.draw(cg, in: CGRect(x: -x * w, y: -(1 - y) * h, width: w, height: h))
        return CGFloat(pixel[3]) / 255
    }

    /// Laisse une mesure et une image au Mac qui fait tourner les essais (`VOLTI_NOTES`).
    static func note(_ text: String, image: UIImage? = nil, name: String = "") {
        guard let folder = ProcessInfo.processInfo.environment["VOLTI_NOTES"].map({ URL(fileURLWithPath: $0) }) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = folder.appendingPathComponent("notes.txt")
        let old = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        try? (old + text + "\n").write(to: log, atomically: true, encoding: .utf8)
        if let data = image?.pngData() { try? data.write(to: folder.appendingPathComponent(name + ".png")) }
    }

    static func stroke(from a: CGPoint, to b: CGPoint, color: UIColor = .black, date: Date = Date()) -> PKStroke {
        let points = stride(from: 0.0, through: 1, by: 0.05).map { t in
            PKStrokePoint(location: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), timeOffset: t, size: CGSize(width: 6, height: 6), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: color), path: PKStrokePath(controlPoints: points, creationDate: date))
    }
}

import PDFKit

/// Petit intermédiaire pour ne pas exposer PDFKit partout dans les tests.
struct PDFKitDocument {
    let document: PDFDocument
    init?(_ url: URL) { guard let d = PDFDocument(url: url) else { return nil }; document = d }
    func rotate(_ angle: Int) { for i in 0..<document.pageCount { document.page(at: i)?.rotation = angle } }
    func write(to url: URL) -> Bool { document.write(to: url) }
}

@Suite("Dessin des pages")
struct RenderingTests {
    func request(_ page: PageRef = PageRef(source: 0), region: CropRect = .full, width: Int = 300, paper: Paper = .white) -> ScoreDocument.Request {
        .init(source: page.source, rotation: page.rotation, region: region, pixelWidth: width, paper: paper)
    }

    @Test("une page droite s'affiche à l'endroit") func upright() async throws {
        let document = try #require(ScoreDocument(url: try Fixture.pdf()))
        #expect(document.size(of: PageRef(source: 0)) == CGSize(width: 300, height: 400))
        let image = try #require(await document.render(request()))
        #expect(image.size == CGSize(width: 300, height: 400))
        #expect(try Fixture.luminance(image, 0.1, 0.07) < 0.1)
        #expect(try Fixture.luminance(image, 0.9, 0.07) > 0.9)
        #expect(try Fixture.luminance(image, 0.1, 0.9) > 0.9)
    }

    @Test("rotation inscrite dans le PDF, rotation demandée, et les deux ensemble") func rotation() async throws {
        let turned = try #require(ScoreDocument(url: try Fixture.pdf(rotation: 90)))
        #expect(turned.size(of: PageRef(source: 0)) == CGSize(width: 400, height: 300))
        let a = try #require(await turned.render(request(width: 400)))
        #expect(try Fixture.luminance(a, 0.93, 0.1) < 0.1, "un quart de tour vers la droite : le carré passe en haut à droite")
        #expect(try Fixture.luminance(a, 0.07, 0.1) > 0.9)

        let straight = try #require(ScoreDocument(url: try Fixture.pdf()))
        let b = try #require(await straight.render(request(PageRef(source: 0, rotation: 90), width: 400)))
        #expect(b.size == CGSize(width: 400, height: 300))
        #expect(try Fixture.luminance(b, 0.93, 0.1) < 0.1)

        let c = try #require(await turned.render(request(PageRef(source: 0, rotation: 90), width: 300)))
        #expect(try Fixture.luminance(c, 0.9, 0.93) < 0.1, "deux quarts de tour : le carré est en bas à droite")
    }

    @Test("cadre de page décalé dans le PDF") func cropBox() async throws {
        let document = try #require(ScoreDocument(url: try Fixture.pdf(cropOffset: 50)))
        #expect(document.size(of: PageRef(source: 0)) == CGSize(width: 300, height: 400))
        let image = try #require(await document.render(request()))
        #expect(try Fixture.luminance(image, 0.1, 0.07) < 0.1)
        #expect(try Fixture.luminance(image, 0.3, 0.07) > 0.9)
    }

    @Test("une région agrandie montre le bon morceau") func region() async throws {
        let document = try #require(ScoreDocument(url: try Fixture.pdf()))
        let image = try #require(await document.render(request(region: CropRect(x: 0, y: 0, width: 0.4, height: 0.3), width: 480)))
        #expect(image.size == CGSize(width: 480, height: 480))
        #expect(try Fixture.luminance(image, 0.25, 0.25) < 0.1)
        #expect(try Fixture.luminance(image, 0.75, 0.25) > 0.9)
    }

    @Test("papier crème et papier de nuit") func papers() async throws {
        let document = try #require(ScoreDocument(url: try Fixture.pdf()))
        let night = try #require(await document.render(request(paper: .night)))
        #expect(try Fixture.luminance(night, 0.1, 0.07) > 0.75, "l'encre devient claire")
        #expect(try Fixture.luminance(night, 0.9, 0.5) < 0.2, "le papier devient sombre")
        let cream = try #require(await document.render(request(paper: .cream)))
        let paper = try Fixture.luminance(cream, 0.9, 0.5)
        #expect(paper > 0.8 && paper < 0.98)
        #expect(try Fixture.luminance(cream, 0.1, 0.07) < 0.1)
    }

    @Test("une page blanche ajoutée a la taille des autres") func blank() async throws {
        let document = try #require(ScoreDocument(url: try Fixture.pdf()))
        let blank = PageRef(source: nil)
        #expect(document.size(of: blank) == CGSize(width: 300, height: 400))
        let image = try #require(await document.render(request(blank)))
        #expect(try Fixture.luminance(image, 0.1, 0.07) > 0.98)
    }

    @Test("les marges sont trouvées, et communes à toutes les pages") func margins() async throws {
        let document = try #require(ScoreDocument(url: try Fixture.pdf(pages: 3)))
        let pages = Score.originalPages(for: UUID(), count: 3)
        let crop = try #require(await document.commonInkBounds(of: pages))
        #expect(crop.x < 0.02 && crop.y < 0.02)
        #expect(abs(crop.x + crop.width - 160.0 / 300) < 0.03, "la barre de la page 3 va jusqu'à 160 points")
        #expect(abs(crop.y + crop.height - 380.0 / 400) < 0.03)
    }

    @Test("les exemples fournis s'ouvrent et ont des marges à rogner", arguments: ["Prélude en do majeur", "Menuet en sol majeur", "Hymne à la joie"])
    func examples(name: String) async throws {
        let package = try #require(Bundle.main.url(forResource: "Exemple - \(name)", withExtension: "volti"))
        let folder = try Fixture.folder()
        #expect(try Tar.extract(package, to: folder) == ["partition.json", "partition.pdf", "mesures.mpos", "audio.mp3"])
        let document = try #require(ScoreDocument(url: folder.appendingPathComponent("partition.pdf")))
        #expect(document.pageCount == (name.hasPrefix("Prélude") ? 3 : 1))
        // Chaque mesure annoncée par MuseScore tombe dans un des systèmes trouvés sur l'image : les deux méthodes se confirment.
        let pages = Score.originalPages(for: UUID(), count: document.pageCount)
        let timing = try #require(ScoreTiming(mpos: String(contentsOf: folder.appendingPathComponent("mesures.mpos"), encoding: .utf8),
                                              pages: pages.map { let s = document.size(of: $0); return .init(width: s.width, height: s.height) }))
        for (i, page) in pages.enumerated() {
            let bands = await document.systems(of: page)
            let boxes = timing.boxes.filter { $0.page == i }
            #expect(!boxes.isEmpty && !bands.isEmpty)
            for box in boxes {
                #expect(bands.contains { abs($0.staffTop - box.rect.y) < 0.006 && abs($0.staffBottom - box.rect.y - box.rect.height) < 0.006 }, "page \(i + 1), mesure à \(box.rect.y)")
            }
        }
        #expect(await document.commonInkBounds(of: Score.originalPages(for: UUID(), count: document.pageCount)) != nil)
    }

    @Test("un fichier abîmé est refusé sans planter") func garbage() throws {
        let url = try Fixture.folder().appendingPathComponent("faux.pdf")
        try Data("%PDF-1.7 n'importe quoi".utf8).write(to: url)
        #expect(ScoreDocument(url: url) == nil)
    }
}

@Suite("Annotations")
struct InkTests {
    let size = CGSize(width: 300, height: 400)

    func content(_ strokes: [PKStroke], _ stamps: [Stamp] = []) -> LayerContent {
        LayerContent(ink: strokes.isEmpty ? Data() : PKDrawing(strokes: strokes).dataRepresentation(), stamps: stamps)
    }

    @Test("tous les symboles ont un tracé") func symbols() {
        for family in SymbolFamily.all {
            for symbol in family.symbols {
                let box = StampArt.art(symbol.kind, size: symbol.size).path.boundingBoxOfPath
                #expect(!box.isNull && max(box.width, box.height) > 2, "\(symbol.name) est vide")
                #expect(abs(box.midX) < 1.5 && abs(box.midY) < 1.5 || symbol.kind.isShape, "\(symbol.name) n'est pas centré")
            }
        }
    }

    @Test("un symbole se dessine là où on l'a posé") func stampPosition() throws {
        let stamp = Stamp(kind: .shape("star"), x: 225, y: 100, size: 60, color: "1A1D24")
        let image = try #require(InkRenderer.image(.init(contents: [content([], [stamp])], pageSize: size, region: .full, pixelWidth: 300, paper: .white)))
        let flat = UIGraphicsImageRenderer(size: image.size).image { c in UIColor.white.setFill(); c.fill(CGRect(origin: .zero, size: image.size)); image.draw(at: .zero) }
        #expect(try Fixture.luminance(flat, 0.75, 0.25) < 0.3)
        #expect(try Fixture.luminance(flat, 0.25, 0.25) > 0.95)
    }

    @Test("l'encre suit la région affichée") func inkRegion() throws {
        let line = Fixture.stroke(from: CGPoint(x: 60, y: 200), to: CGPoint(x: 240, y: 200))
        let image = try #require(InkRenderer.image(.init(contents: [content([line])], pageSize: size, region: CropRect(x: 0, y: 0.4, width: 1, height: 0.2), pixelWidth: 600, paper: .white)))
        #expect(image.size == CGSize(width: 600, height: 160))
        let flat = UIGraphicsImageRenderer(size: image.size).image { c in UIColor.white.setFill(); c.fill(CGRect(origin: .zero, size: image.size)); image.draw(at: .zero) }
        #expect(try Fixture.luminance(flat, 0.5, 0.5) < 0.4)
        #expect(try Fixture.luminance(flat, 0.5, 0.1) > 0.95)
    }

    @Test("un trait est dessiné d'un bout à l'autre, à la taille d'un écran", arguments: [600, 1640, 2400])
    func wholeStroke(width: Int) async throws {
        let red = Fixture.stroke(from: CGPoint(x: 180, y: 360), to: CGPoint(x: 330, y: 400), color: .red)
        let layer = content([red])
        for region in [CropRect.full, CropRect(x: 0.06, y: 0.05, width: 0.88, height: 0.9)] {
            let r = InkRenderer.Request(contents: [layer], pageSize: CGSize(width: 595, height: 842), region: region, pixelWidth: width, paper: .white)
            let start = Date()
            let image = try #require(await Task.detached { InkRenderer.image(r) }.value)
            let time = Date().timeIntervalSince(start)
            let found = try (1..<20).filter { i in
                let t = Double(i) / 20
                let x = ((180 + 150 * t) / 595 - region.x) / region.width, y = ((360 + 40 * t) / 842 - region.y) / region.height
                return try Fixture.alpha(image, x, y) > 0.3
            }
            Fixture.note("largeur \(width), région \(region.width) : \(found.count)/19 points, \(String(format: "%.2f", time)) s", image: image, name: "trait-\(width)-\(region.width)")
            #expect(found.count == 19)
        }
    }

    @Test("rien à dessiner : pas d'image") func empty() {
        #expect(InkRenderer.image(.init(contents: [LayerContent()], pageSize: size, region: .full, pixelWidth: 100, paper: .white)) == nil)
    }

    @Test("deux iPad annotent la même page : on garde les traits des deux") func mergeStrokes() throws {
        let day = Date(timeIntervalSince1970: 1_766_000_000)
        let common = Fixture.stroke(from: .zero, to: CGPoint(x: 50, y: 50), date: day)
        let mine = Fixture.stroke(from: CGPoint(x: 10, y: 80), to: CGPoint(x: 90, y: 80), date: day + 10)
        let theirs = Fixture.stroke(from: CGPoint(x: 10, y: 120), to: CGPoint(x: 90, y: 120), date: day + 20)
        let erased = Fixture.stroke(from: CGPoint(x: 10, y: 160), to: CGPoint(x: 90, y: 160), date: day + 5)
        let s1 = Stamp(kind: .text("4"), x: 1, y: 1, size: 12), s2 = Stamp(kind: .text("5"), x: 2, y: 2, size: 12)
        let e = JSONEncoder.volti
        let base = try e.encode(content([common, erased]))
        let local = try e.encode(content([common, erased, mine], [s1]))
        let remote = try e.encode(content([common, theirs], [s2]))
        let merged = try JSONDecoder.volti.decode(LayerContent.self, from: try #require(InkRenderer.merge(base: base, local: local, remote: remote)))
        #expect(try PKDrawing(data: merged.ink).strokes.count == 3, "commun + le mien + le sien ; le trait gommé ailleurs disparaît")
        #expect(Set(merged.stamps.map(\.id)) == [s1.id, s2.id])
    }

    @Test("l'outil enregistré revient identique") func tools() throws {
        for kind in [SavedTool.Kind.pen, .pencil, .marker, .monoline, .fountain] {
            let saved = SavedTool(kind: kind, color: "2A4B9B", width: 6)
            let back = PencilTools.saved(PencilTools.tool(saved), previous: SavedTool())
            #expect(back.kind == kind && back.color == "2A4B9B")
        }
        #expect(PencilTools.saved(PencilTools.tool(SavedTool(kind: .eraser)), previous: SavedTool()).kind == .eraser)
    }
}

extension Stamp.Kind { var isShape: Bool { if case .shape = self { true } else { false } } }
