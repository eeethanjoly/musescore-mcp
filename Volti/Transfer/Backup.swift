import Foundation

/// Toute la bibliothèque dans un seul fichier, lisible aussi sur un ordinateur (archive .tar).
@MainActor
struct Backup {
    let library: Library

    enum Failure: LocalizedError {
        case notABackup
        var errorDescription: String? { "Ce fichier n'est pas une sauvegarde de Volti." }
    }

    func create() async throws -> URL {
        library.saveLocalNow()
        let root = library.paths.root, records = library.paths.records, blobs = library.paths.blobs, local = library.paths.localState
        let name = "Volti sauvegarde \(Library.day(Date())).tar"
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let note = folder.appendingPathComponent("volti.json")
            try Data(#"{"app":"volti","format":1}"#.utf8).write(to: note)
            var entries: [(path: String, file: URL)] = [(path: "volti.json", file: note)]
            let base = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            for directory in [records, blobs] {
                guard let walker = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
                for case let file as URL in walker where file.pathExtension != "tmp" {
                    guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                    let path = file.standardizedFileURL.resolvingSymlinksInPath().path
                    if path.hasPrefix(base) { entries.append((path: String(path.dropFirst(base.count)), file: file)) }
                }
            }
            if fm.fileExists(atPath: local.path) { entries.append((path: "appareil.json", file: local)) }
            let target = folder.appendingPathComponent(name)
            try Tar.write(entries: entries, to: target)
            return target
        }.value
    }

    /// Ajoute le contenu d'une sauvegarde. Ce qui est déjà là et identique ne bouge pas ;
    /// une fiche différente est remplacée par celle de la sauvegarde.
    func restore(from url: URL) async throws -> Int {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let store = library.store, blobs = library.blobs
        let count = try await Task.detached(priority: .userInitiated) { () -> Int in
            let fm = FileManager.default
            let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? fm.removeItem(at: folder) }
            let paths: [String]
            do { paths = try Tar.extract(url, to: folder) } catch Tar.Failure.notAnArchive { throw Failure.notABackup }
            guard paths.contains("volti.json") else { throw Failure.notABackup }
            for path in paths where path.hasPrefix("fichiers/") {
                let file = folder.appendingPathComponent(path)
                let parts = file.lastPathComponent.split(separator: ".")
                guard parts.count == 2, try Digest.sha256(fileAt: file) == parts[0] else { continue } // fichier abîmé : ignoré
                _ = try blobs.add(fileAt: file)
            }
            var scores = 0
            for path in paths where path.hasPrefix("fiches/") && path.hasSuffix(".json") {
                let id = String(path.dropFirst("fiches/".count).dropLast(".json".count))
                guard RecordID.isValid(id) else { continue }
                try store.write(id, Data(contentsOf: folder.appendingPathComponent(path)))
                if id.hasPrefix("score/") { scores += 1 }
            }
            return scores
        }.value
        library.reloadEverything()
        library.onLocalChange()
        return count
    }
}
