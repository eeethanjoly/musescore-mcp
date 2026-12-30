import Foundation
import PDFKit

/// Fabrique une partition à partir de pages prises dans d'autres : fusionner, extraire, découper un recueil.
/// Les originaux ne bougent pas ; annotations, recadrages et renvois suivent.
@MainActor
struct Assembler {
    let library: Library

    enum Failure: LocalizedError {
        case unavailable(String), empty
        var errorDescription: String? {
            switch self {
            case let .unavailable(title): "Le PDF de « \(title) » n'est pas sur cet appareil."
            case .empty: "Ces pages sont vides."
            }
        }
    }

    private struct Piece { var score: Score; var pages: [PageRef] }

    /// Plusieurs partitions à la suite, avec un signet par morceau.
    func merge(_ ids: [UUID], title: String) async throws -> Score {
        var pieces: [Piece] = []
        for id in ids { if let s = try current(id) { pieces.append(Piece(score: s, pages: s.pages)) } }
        guard let first = pieces.first?.score else { throw Failure.empty }
        var new = try await build(pieces, title: title)
        let composers = Set(pieces.map(\.score.composer).filter { !$0.isEmpty })
        new.composer = composers.count == 1 ? composers.first ?? "" : ""
        new.genre = Set(pieces.map(\.score.genre)).count == 1 ? first.genre : ""
        new.tags = pieces.flatMap(\.score.tags).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        library.save(new)
        return new
    }

    /// Le passage couvert par un signet devient une partition à part.
    func extract(_ mark: Bookmark, from id: UUID) async throws -> Score {
        guard let score = try current(id), let range = score.range(of: mark) else { throw Failure.empty }
        var new = try await build([Piece(score: score, pages: Array(score.pages[range]))], title: mark.title)
        new.bookmarks = []
        new.composer = score.composer
        new.genre = score.genre
        new.tags = score.tags
        library.save(new)
        return new
    }

    /// La partition, avec sa liste de pages à jour même si elle n'a jamais été ouverte.
    private func current(_ id: UUID) throws -> Score? {
        guard var s = library.scores[id] else { return nil }
        guard library.isAvailable(s) else { throw Failure.unavailable(s.title) }
        if s.pages.isEmpty, let document = ScoreDocument(url: library.blobs.url(s.file)) { s.reconcilePages(pdfPageCount: document.pageCount) }
        return s
    }

    private func build(_ pieces: [Piece], title: String) async throws -> Score {
        // Chaque page du PDF n'est copiée qu'une fois, même si elle apparaît plusieurs fois.
        struct Source: Hashable { var file: FileRef; var page: Int }
        var order: [Source] = [], place: [Source: Int] = [:]
        for p in pieces { for page in p.pages { if let n = page.source {
            let s = Source(file: p.score.file, page: n)
            if place[s] == nil { place[s] = order.count; order.append(s) }
        } } }
        guard !order.isEmpty else { throw Failure.empty }
        let blobs = library.blobs, wanted = order.map { ($0.file, $0.page) }
        let file = try await Task.detached(priority: .userInitiated) { try Self.write(wanted, blobs: blobs) }.value

        var new = Score(title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Sans titre" : title, file: file)
        new.sourceCount = order.count
        // Autant de calques que la partition qui en a le plus : le premier avec le premier, et ainsi de suite.
        let layers = pieces.map(\.score.layers).max { $0.count < $1.count } ?? []
        for (i, layer) in layers.enumerated() {
            if i < new.layers.count { new.layers[i].name = layer.name; new.layers[i].isVisible = layer.isVisible }
            else { new.layers.append(AnnotationLayer(name: layer.name, isVisible: layer.isVisible)) }
        }
        for p in pieces {
            var renamed: [UUID: UUID] = [:]
            for page in p.pages {
                var copy = page
                copy.id = UUID()
                copy.source = page.source.flatMap { place[Source(file: p.score.file, page: $0)] }
                renamed[page.id] = copy.id
                new.pages.append(copy)
                new.bars[copy.id.uuidString] = p.score.bars[page.id.uuidString]
                for (i, layer) in p.score.layers.enumerated() {
                    let content = library.layerContent(score: p.score.id, page: page.id, layer: layer.id)
                    if !content.isEmpty { library.save(content, score: new.id, page: copy.id, layer: new.layers[i].id) }
                }
            }
            if pieces.count > 1, let a = p.pages.first, let b = p.pages.last, let first = renamed[a.id] {
                new.bookmarks.append(Bookmark(title: p.score.title, page: first, endPage: renamed[b.id]))
            }
            for mark in p.score.bookmarks { if let page = renamed[mark.page] { new.bookmarks.append(Bookmark(title: mark.title, page: page, endPage: mark.endPage.flatMap { renamed[$0] })) } }
            for link in p.score.links {
                if let from = renamed[link.page], let to = renamed[link.target] { new.links.append(JumpLink(page: from, x: link.x, y: link.y, target: to, isReturn: link.isReturn)) }
            }
            for track in p.score.audio where !track.isTimed && pieces.count > 1 {
                var t = track
                t.id = UUID()
                t.turns = track.turns.compactMap { cue in renamed[cue.page].map { TurnCue(time: cue.time, page: $0) } }
                new.audio.append(t)
            }
        }
        new.beat = pieces[0].score.beat
        return new
    }

    nonisolated private static func write(_ pages: [(FileRef, Int)], blobs: BlobStore) throws -> FileRef {
        let out = PDFDocument()
        var open: [FileRef: PDFDocument] = [:]
        for (file, n) in pages {
            if open[file] == nil { open[file] = PDFDocument(url: blobs.url(file)) }
            guard let page = open[file]?.page(at: n)?.copy() as? PDFPage else { throw CocoaError(.fileReadCorruptFile) }
            out.insert(page, at: out.pageCount)
        }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: target) }
        guard out.write(to: target), CGPDFDocument(target as CFURL)?.numberOfPages == pages.count else { throw CocoaError(.fileWriteUnknown) }
        return try blobs.add(fileAt: target, ext: "pdf")
    }
}

/// Le sommaire rangé dans un PDF par son éditeur.
enum PDFOutlineReader {
    static func entries(of document: PDFDocument) -> [IndexEntry] {
        guard let root = document.outlineRoot else { return [] }
        var found: [IndexEntry] = []
        func visit(_ node: PDFOutline, depth: Int) {
            for i in 0..<node.numberOfChildren where found.count < 3000 {
                guard let child = node.child(at: i) else { continue }
                let page = child.destination?.page ?? (child.action as? PDFActionGoTo)?.destination.page
                let title = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if let page, !title.isEmpty { found.append(IndexEntry(title: String(title.prefix(200)), page: document.index(for: page) + 1)) }
                if depth < 3 { visit(child, depth: depth + 1) }
            }
        }
        visit(root, depth: 0)
        return found
    }

    static func entries(at url: URL) async -> [IndexEntry] {
        await Task.detached(priority: .userInitiated) { PDFDocument(url: url).map(entries) ?? [] }.value
    }
}
