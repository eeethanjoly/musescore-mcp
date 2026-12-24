import CoreGraphics
import PDFKit
import UIKit
import UniformTypeIdentifiers

enum ImportFailure: LocalizedError {
    case locked(String), unreadable(String), unsupported(String), museScore(String)

    var errorDescription: String? {
        switch self {
        case let .locked(n): "« \(n) » est protégé par un mot de passe."
        case let .unreadable(n): "« \(n) » est illisible ou abîmé."
        case let .unsupported(n): "« \(n) » n'est ni un PDF ni une image."
        case let .museScore(n): "« \(n) » est un fichier MuseScore : exporte-le en PDF, ou utilise le script fourni pour ton PC."
        }
    }
}

struct ImportSummary: Equatable {
    var added: [UUID] = []
    var alreadyThere: [String] = []
    var problems: [String] = []

    var message: String {
        var parts: [String] = []
        if !added.isEmpty { parts.append(plural(added.count, "partition ajoutée", "partitions ajoutées")) }
        if !alreadyThere.isEmpty { parts.append(plural(alreadyThere.count, "déjà dans ta bibliothèque", "déjà dans ta bibliothèque")) }
        parts.append(contentsOf: problems)
        return parts.isEmpty ? "Rien à importer." : parts.joined(separator: ". ")
    }
}

/// Fait entrer des fichiers dans la bibliothèque.
@MainActor
struct Importer {
    let library: Library

    static let types: [UTType] = [.pdf, .image]

    func add(_ urls: [URL]) async -> ImportSummary {
        var summary = ImportSummary()
        for url in urls {
            do {
                if let id = try await add(url) { summary.added.append(id) } else { summary.alreadyThere.append(url.lastPathComponent) }
            } catch {
                summary.problems.append(error.localizedDescription)
            }
        }
        return summary
    }

    /// - Returns: la nouvelle partition, ou `nil` si ce fichier est déjà là.
    func add(_ url: URL, name: String? = nil) async throws -> UUID? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fileName = name ?? url.lastPathComponent
        let blobs = library.blobs
        let prepared = try await Task.detached(priority: .userInitiated) { try Self.prepare(url, name: fileName, blobs: blobs) }.value
        return store(prepared, fileName: fileName)
    }

    func add(images: [UIImage], title: String) async throws -> UUID? {
        guard !images.isEmpty else { return nil }
        let blobs = library.blobs
        let prepared = try await Task.detached(priority: .userInitiated) {
            Prepared(file: try blobs.add(Self.pdf(from: images), ext: "pdf"), pages: images.count, title: title, author: nil)
        }.value
        return store(prepared, fileName: title + ".pdf")
    }

    /// Remplace le PDF d'une partition en gardant annotations, signets et réglages.
    func replaceFile(of score: UUID, with url: URL) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let blobs = library.blobs, name = url.lastPathComponent
        let prepared = try await Task.detached(priority: .userInitiated) { try Self.prepare(url, name: name, blobs: blobs) }.value
        library.update(score) {
            $0.file = prepared.file
            $0.reconcilePages(pdfPageCount: prepared.pages)
        }
    }

    private struct Prepared: Sendable { var file: FileRef; var pages: Int; var title: String?; var author: String? }

    private func store(_ p: Prepared, fileName: String) -> UUID? {
        guard library.score(withFile: p.file.hash) == nil else { return nil }
        let guess = TitleGuess.from(fileName: fileName)
        var score = Score(title: guess.title, composer: guess.composer, file: p.file)
        // Un nom de fichier sans espace ni accent (« scan0012 ») vaut moins que le titre inscrit dans le PDF.
        if let title = p.title, guess.composer.isEmpty, !fileName.contains(" "), fileName.contains(where: \.isNumber) || fileName.count < 6 {
            score.title = title
        }
        if score.composer.isEmpty, let author = p.author, author.count < 60, author.contains(" ") { score.composer = author }
        score.reconcilePages(pdfPageCount: p.pages)
        library.save(score)
        return score.id
    }

    nonisolated private static func prepare(_ url: URL, name: String, blobs: BlobStore) throws -> Prepared {
        let ext = (name as NSString).pathExtension.lowercased()
        if ["mscz", "mscx", "musicxml", "mxl"].contains(ext) { throw ImportFailure.museScore(name) }
        // Un fichier iCloud peut n'être pas encore descendu : la lecture coordonnée l'attend.
        var result: Result<Prepared, Error> = .failure(ImportFailure.unreadable(name))
        var coordination: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordination) { local in
            result = Result { try read(local, name: name, ext: ext, blobs: blobs) }
        }
        if let coordination { throw coordination }
        return try result.get()
    }

    nonisolated private static func read(_ url: URL, name: String, ext: String, blobs: BlobStore) throws -> Prepared {
        if let image = ext == "pdf" ? nil : UIImage(contentsOfFile: url.path) {
            return Prepared(file: try blobs.add(pdf(from: [image]), ext: "pdf"), pages: 1, title: nil, author: nil)
        }
        let head = try FileHandle(forReadingFrom: url).read(upToCount: 1024) ?? Data()
        guard head.range(of: Data("%PDF".utf8)) != nil else {
            if ext == "pdf" { throw ImportFailure.unreadable(name) }
            throw ImportFailure.unsupported(name)
        }
        guard let document = PDFDocument(url: url) else { throw ImportFailure.unreadable(name) }
        guard !document.isLocked else { throw ImportFailure.locked(name) }
        guard document.pageCount > 0 else { throw ImportFailure.unreadable(name) }
        let info = document.documentAttributes ?? [:]
        func text(_ key: PDFDocumentAttribute) -> String? {
            guard let t = (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), t.count > 1, t.count < 120 else { return nil }
            return t
        }
        let title = text(.titleAttribute), author = text(.authorAttribute)
        // Les notes faites dans une autre app (Aperçu, GoodNotes…) sont fondues dans la page : elles restent visibles.
        let hasNotes = (0..<document.pageCount).contains { i in
            document.page(at: i)?.annotations.contains { $0.type != "Link" && $0.type != "Popup" } ?? false
        }
        if hasNotes || document.isEncrypted {
            let flat = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
            defer { try? FileManager.default.removeItem(at: flat) }
            if document.write(to: flat, withOptions: [.burnInAnnotationsOption: true]), CGPDFDocument(flat as CFURL)?.numberOfPages == document.pageCount {
                return Prepared(file: try blobs.add(fileAt: flat, ext: "pdf"), pages: document.pageCount, title: title, author: author)
            }
        }
        return Prepared(file: try blobs.add(fileAt: url, ext: "pdf"), pages: document.pageCount, title: title, author: author)
    }

    /// Des photos deviennent un PDF, une image par page, à la largeur d'une feuille A4.
    nonisolated static func pdf(from images: [UIImage]) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842)).pdfData { context in
            for image in images where image.size.width > 0 {
                let landscape = image.size.width > image.size.height
                let width: CGFloat = landscape ? 842 : 595
                let page = CGRect(x: 0, y: 0, width: width, height: width * image.size.height / image.size.width)
                context.beginPage(withBounds: page, pageInfo: [:])
                // 2200 pixels de large : net à l'écran comme sur papier, sans fichiers énormes.
                let scale = min(2200 / max(image.size.width * image.scale, 1), 1)
                let target = CGSize(width: image.size.width * image.scale * scale, height: image.size.height * image.scale * scale)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                format.opaque = true
                let data = UIGraphicsImageRenderer(size: target, format: format).jpegData(withCompressionQuality: 0.82) { _ in
                    image.draw(in: CGRect(origin: .zero, size: target))
                }
                (UIImage(data: data) ?? image).draw(in: page)
            }
        }
    }
}
