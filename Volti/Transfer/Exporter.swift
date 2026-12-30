import CoreGraphics
import PencilKit
import UIKit

/// Fabrique des PDF à partager : l'original, ou la version annotée telle qu'on la joue.
@MainActor
struct Exporter {
    let library: Library

    enum Failure: LocalizedError {
        case unavailable, failed
        var errorDescription: String? {
            switch self {
            case .unavailable: "Ce fichier n'est pas encore sur cet appareil."
            case .failed: "Le PDF n'a pas pu être créé."
            }
        }
    }

    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Partage-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func fileName(_ score: Score) -> String {
        let raw = score.composer.isEmpty ? score.title : "\(score.composer) - \(score.title)"
        let clean = raw.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")).joined(separator: " ")
        return String(clean.prefix(120)).trimmingCharacters(in: .whitespaces)
    }

    func original(_ score: Score) throws -> URL {
        guard library.isAvailable(score) else { throw Failure.unavailable }
        let target = try Self.folder().appendingPathComponent(Self.fileName(score) + ".pdf")
        try FileManager.default.copyItem(at: library.blobs.url(score.file), to: target)
        return target
    }

    func annotated(_ score: Score) async throws -> URL {
        try await annotated([score], name: Self.fileName(score) + " (annoté)")
    }

    /// Plusieurs partitions à la suite dans un seul PDF (une setlist).
    func annotated(_ scores: [Score], name: String) async throws -> URL {
        var jobs: [Job] = []
        for score in scores {
            guard library.isAvailable(score), let document = ScoreDocument(url: library.blobs.url(score.file), clean: score.clean) else { throw Failure.unavailable }
            var score = score
            score.reconcilePages(pdfPageCount: document.pageCount)
            let layers = score.layers.filter(\.isVisible)
            for page in score.pages {
                jobs.append(Job(document: document, page: page, size: document.size(of: page),
                                contents: layers.map { library.layerContent(score: score.id, page: page.id, layer: $0.id) }))
            }
        }
        guard !jobs.isEmpty else { throw Failure.failed }
        let safe = String(name.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")).joined(separator: " ").prefix(120))
        let target = try Self.folder().appendingPathComponent(safe + ".pdf")
        let list = jobs
        try await Task.detached(priority: .userInitiated) { try await Self.write(list, to: target) }.value
        return target
    }

    private struct Job: Sendable { var document: ScoreDocument; var page: PageRef; var size: CGSize; var contents: [LayerContent] }

    nonisolated private static func write(_ jobs: [Job], to target: URL) async throws {
        var box = CGRect(origin: .zero, size: jobs[0].size)
        guard let c = CGContext(target as CFURL, mediaBox: &box, nil) else { throw Failure.failed }
        for job in jobs {
            var media = CGRect(origin: .zero, size: job.size)
            c.beginPage(mediaBox: &media)
            c.saveGState()
            // Comme à l'écran : origine en haut à gauche.
            c.translateBy(x: 0, y: job.size.height)
            c.scaleBy(x: 1, y: -1)
            await job.document.draw(source: job.page.source, rotation: job.page.rotation, size: job.size, in: c)
            for content in job.contents {
                if let drawing = InkRenderer.drawing(content.ink), !drawing.strokes.isEmpty {
                    let bounds = drawing.bounds.intersection(CGRect(origin: .zero, size: job.size)).insetBy(dx: -2, dy: -2)
                    if bounds.width > 0, bounds.height > 0 {
                        let ink = InkRenderer.inkImage(drawing, region: bounds, scale: 3, paper: .white)
                        UIGraphicsPushContext(c)
                        ink.draw(in: bounds)
                        UIGraphicsPopContext()
                    }
                }
                StampArt.draw(content.stamps, in: c, paper: .white)
            }
            c.restoreGState()
            c.endPage()
        }
        c.closePDF()
    }
}

/// Vignettes de la bibliothèque : dessinées une fois, gardées sur le disque.
@MainActor
final class Thumbnails {
    private let library: Library
    private let memory = NSCache<NSString, UIImage>()
    private var running: [String: Task<UIImage?, Never>] = [:]

    init(library: Library) {
        self.library = library
        memory.countLimit = 400
    }

    private func key(_ score: Score) -> String {
        let first = score.pages.first
        return "\(score.file.hash.prefix(24))-\(first?.source ?? 0)-\(first?.rotation ?? 0)" + (score.clean > 0 ? "-n\(score.clean)" : "")
    }

    func cached(_ score: Score) -> UIImage? { memory.object(forKey: key(score) as NSString) }

    func image(_ score: Score) async -> UIImage? {
        if let hit = cached(score) { return hit }
        let key = key(score)
        if let task = running[key] { return await task.value }
        let file = library.paths.thumbnails.appendingPathComponent(key + ".jpg")
        let source = library.blobs.url(score.file)
        let page = score.pages.first ?? PageRef(source: 0), clean = score.clean
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            if let saved = UIImage(contentsOfFile: file.path) { return saved.preparingForDisplay() }
            guard let document = ScoreDocument(url: source, clean: clean) else { return nil }
            let image = await document.render(.init(source: page.source, rotation: page.rotation, region: .full, pixelWidth: 480, paper: .white))
            if let data = image?.jpegData(compressionQuality: 0.8) { try? data.write(to: file, options: .atomic) }
            return image
        }
        running[key] = task
        let image = await task.value
        running[key] = nil
        if let image { memory.setObject(image, forKey: key as NSString) }
        return image
    }
}
