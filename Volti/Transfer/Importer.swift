import CoreGraphics
import PDFKit
import UIKit
import UniformTypeIdentifiers

enum ImportFailure: LocalizedError {
    case locked(String), unreadable(String), unsupported(String), museScore(String), package(String)

    var errorDescription: String? {
        switch self {
        case let .locked(n): "« \(n) » est protégé par un mot de passe."
        case let .unreadable(n): "« \(n) » est illisible ou abîmé."
        case let .unsupported(n): "« \(n) » n'est ni un PDF ni une image."
        case let .museScore(n): "« \(n) » est un fichier MuseScore : passe-le par « MuseScore vers Volti » sur ton PC, ou exporte-le en PDF."
        case let .package(n): "« \(n) » est incomplet ou abîmé."
        }
    }
}

struct ImportSummary: Equatable {
    var added: [UUID] = []
    var updated: [UUID] = []
    var alreadyThere: [String] = []
    var problems: [String] = []

    var message: String {
        var parts: [String] = []
        if !added.isEmpty { parts.append(plural(added.count, "partition ajoutée", "partitions ajoutées")) }
        if !updated.isEmpty { parts.append(plural(updated.count, "partition mise à jour, annotations gardées", "partitions mises à jour, annotations gardées")) }
        if !alreadyThere.isEmpty { parts.append(plural(alreadyThere.count, "déjà dans ta bibliothèque", "déjà dans ta bibliothèque")) }
        parts.append(contentsOf: problems)
        return parts.isEmpty ? "Rien à importer." : parts.joined(separator: ". ")
    }
}

extension UTType {
    /// Partition MuseScore préparée sur le PC : PDF, son et minutage.
    static let volti = UTType(exportedAs: "fr.volti.partition", conformingTo: .data)
}

/// Fait entrer des fichiers dans la bibliothèque.
@MainActor
struct Importer {
    let library: Library

    static let types: [UTType] = [.pdf, .image, .volti]

    enum Intake: Equatable { case added(UUID), updated(UUID), known }

    func add(_ urls: [URL]) async -> ImportSummary {
        var summary = ImportSummary()
        for url in urls {
            do {
                switch try await take(url) {
                case let .added(id): summary.added.append(id)
                case let .updated(id): summary.updated.append(id)
                case .known: summary.alreadyThere.append(url.lastPathComponent)
                }
            } catch {
                summary.problems.append(error.localizedDescription)
            }
        }
        return summary
    }

    /// - Returns: la nouvelle partition, ou `nil` si ce fichier est déjà là.
    func add(_ url: URL, name: String? = nil) async throws -> UUID? {
        switch try await take(url, name: name) {
        case let .added(id), let .updated(id): id
        case .known: nil
        }
    }

    func take(_ url: URL, name: String? = nil) async throws -> Intake {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let fileName = name ?? url.lastPathComponent
        let blobs = library.blobs
        if (fileName as NSString).pathExtension.lowercased() == "volti" {
            return store(try await Task.detached(priority: .userInitiated) { try Self.unpack(url, name: fileName, blobs: blobs) }.value)
        }
        let prepared = try await Task.detached(priority: .userInitiated) { try Self.prepare(url, name: fileName, blobs: blobs) }.value
        return store(prepared, fileName: fileName).map(Intake.added) ?? .known
    }

    // MARK: Paquets MuseScore

    private struct Package: Sendable {
        var id: UUID?
        var title: String
        var composer: String
        var file: FileRef
        var pages: Int
        var timing: ScoreTiming?
        var audio: AudioTrack?
    }

    private struct PackageNote: Decodable { var id: String?; var title: String?; var composer: String? }

    /// Une partition déjà venue du même fichier MuseScore est mise à jour : annotations, signets et réglages restent.
    private func store(_ p: Package) -> Intake {
        func fill(_ s: inout Score) {
            s.file = p.file
            s.timing = p.timing
            s.kit = nil
            s.origin = p.id ?? s.origin
            s.reconcilePages(pdfPageCount: p.pages)
            s.audio.removeAll(where: \.isTimed)
            if let audio = p.audio { s.audio.insert(audio, at: 0) }
        }
        // Même fichier MuseScore, ou même PDF importé avant : on enrichit la partition qui est déjà là.
        let old = library.scores.values.first { p.id != nil && ($0.id == p.id || $0.origin == p.id) } ?? library.score(withFile: p.file.hash)
        if let old {
            let id = old.id
            library.update(id, fill)
            let new = library.scores[id]
            return new?.file == old.file && new?.timing == old.timing && new?.audio == old.audio ? .known : .updated(id)
        }
        var score = Score(id: p.id ?? UUID(), title: p.title, composer: p.composer, file: p.file)
        fill(&score)
        library.save(score)
        return .added(score.id)
    }

    /// Paquet arrivé par la synchronisation : ajoute le son et le suivi à une partition déjà là.
    func openKit(of score: UUID) async throws {
        guard let kit = library.scores[score]?.kit, library.blobs.contains(kit) else { return }
        let blobs = library.blobs, url = blobs.url(kit)
        let p = try await Task.detached(priority: .userInitiated) { try Self.unpack(url, name: "paquet.volti", blobs: blobs) }.value
        library.update(score) { s in
            guard s.kit == kit else { return }
            s.kit = nil
            s.file = p.file
            s.timing = p.timing
            s.reconcilePages(pdfPageCount: p.pages)
            s.audio.removeAll(where: \.isTimed)
            if let audio = p.audio { s.audio.insert(audio, at: 0) }
        }
    }

    nonisolated private static func unpack(_ url: URL, name: String, blobs: BlobStore) throws -> Package {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        guard let paths = try? Tar.extract(url, to: folder), paths.contains("partition.pdf"),
              let document = ScoreDocument(url: folder.appendingPathComponent("partition.pdf")) else { throw ImportFailure.package(name) }
        let note = (try? Data(contentsOf: folder.appendingPathComponent("partition.json"))).flatMap { try? JSONDecoder().decode(PackageNote.self, from: $0) }
        let guess = TitleGuess.from(fileName: name)
        let sizes = Score.originalPages(for: UUID(), count: document.pageCount).map {
            let s = document.size(of: $0)
            return PageGeometry.Size(width: s.width, height: s.height)
        }
        let timing = (try? String(contentsOf: folder.appendingPathComponent("mesures.mpos"), encoding: .utf8)).flatMap { ScoreTiming(mpos: $0, pages: sizes) }
        var audio: AudioTrack?
        let sound = folder.appendingPathComponent("audio.mp3")
        if paths.contains("audio.mp3"), let seconds = try? AudioLength.seconds(of: sound) {
            let file = try blobs.add(fileAt: sound, ext: "mp3")
            // Même son, même fiche : deux appareils qui déballent le même paquet ne font pas de doublon.
            audio = AudioTrack(id: UUID.derived(from: file.hash), title: "MuseScore", file: file, duration: seconds, isTimed: true)
        }
        return Package(id: note?.id.flatMap(UUID.init(uuidString:)), title: note?.title.flatMap { $0.isEmpty ? nil : $0 } ?? guess.title,
                       composer: note?.composer ?? guess.composer, file: try blobs.add(fileAt: folder.appendingPathComponent("partition.pdf"), ext: "pdf"),
                       pages: document.pageCount, timing: timing, audio: audio)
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
            // Les mesures de l'ancien fichier ne tombent plus au bon endroit.
            $0.timing = nil
            $0.reconcilePages(pdfPageCount: prepared.pages)
        }
    }

    private struct Prepared: Sendable { var file: FileRef; var pages: Int; var title: String?; var author: String?; var outline: [IndexEntry] = [] }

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
        // Un recueil arrive avec son sommaire : il devient des signets, trouvables dans la recherche.
        if p.outline.count > 1 { score.addBookmarks(p.outline) }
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
        let outline = PDFOutlineReader.entries(of: document)
        // Les notes faites dans une autre app (Aperçu, GoodNotes…) sont fondues dans la page : elles restent visibles.
        let hasNotes = (0..<document.pageCount).contains { i in
            document.page(at: i)?.annotations.contains { $0.type != "Link" && $0.type != "Popup" } ?? false
        }
        if hasNotes || document.isEncrypted {
            let flat = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
            defer { try? FileManager.default.removeItem(at: flat) }
            if document.write(to: flat, withOptions: [.burnInAnnotationsOption: true]), CGPDFDocument(flat as CFURL)?.numberOfPages == document.pageCount {
                return Prepared(file: try blobs.add(fileAt: flat, ext: "pdf"), pages: document.pageCount, title: title, author: author, outline: outline)
            }
        }
        return Prepared(file: try blobs.add(fileAt: url, ext: "pdf"), pages: document.pageCount, title: title, author: author, outline: outline)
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
