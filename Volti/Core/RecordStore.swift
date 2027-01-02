import Foundation

/// Où sont rangées les données de Volti sur l'appareil.
struct LibraryPaths: Sendable {
    let root: URL

    var records: URL { root.appendingPathComponent("fiches", isDirectory: true) }
    var blobs: URL { root.appendingPathComponent("fichiers", isDirectory: true) }
    var dirty: URL { root.appendingPathComponent("synchro/modifies", isDirectory: true) }
    var syncState: URL { root.appendingPathComponent("synchro/etat.json") }
    var thumbnails: URL { root.appendingPathComponent("vignettes", isDirectory: true) }
    var localState: URL { root.appendingPathComponent("appareil.json") }

    init(root: URL) { self.root = root }

    func prepare() throws {
        for url in [records, blobs, dirty, thumbnails] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}

/// Identifiants des fiches synchronisées.
enum RecordID {
    static func score(_ id: UUID) -> String { "score/\(id.short)" }
    static func setlist(_ id: UUID) -> String { "setlist/\(id.short)" }
    static func ink(score: UUID, page: UUID, layer: UUID) -> String { "ink/\(score.short)/\(page.short)/\(layer.short)" }
    static func stamp(_ id: UUID) -> String { "stamp/\(id.short)" }
    static func inkPrefix(score: UUID) -> String { "ink/\(score.short)/" }

    /// Un identifiant venu du réseau ne doit jamais désigner autre chose qu'une fiche.
    static func isValid(_ id: String) -> Bool {
        guard id.count <= 200, let kind = id.split(separator: "/").first else { return false }
        guard ["score", "setlist", "ink", "stamp"].contains(String(kind)) else { return false }
        return id.unicodeScalars.allSatisfy { $0 == "/" || $0 == "-" || ("a"..."z").contains($0) || ("0"..."9").contains($0) }
            && !id.contains("//") && !id.hasSuffix("/")
    }
}

/// Les fiches (partitions, setlists, encre), une par fichier, avec le suivi de ce qui reste à envoyer.
///
/// Quand une fiche change sur l'appareil, sa version synchronisée est mise de côté :
/// c'est la « base » qui permet de fusionner proprement si un autre appareil l'a changée aussi.
final class RecordStore: @unchecked Sendable {
    enum Origin: Sendable { case local, remote }

    struct SyncState: Codable, Sendable {
        var server: String = ""
        var cursor: Int = 0
        /// Numéro de version connu du serveur, par fiche.
        var seq: [String: Int] = [:]
    }

    struct Pending: Sendable {
        var id: String
        /// `nil` si la fiche a été supprimée.
        var body: Data?
        /// Dernière version commune avec le serveur, si on la connaît.
        var base: Data?
        var seq: Int
    }

    let paths: LibraryPaths
    private let lock = NSLock()
    private var state: SyncState
    private let fm = FileManager.default

    init(paths: LibraryPaths) throws {
        self.paths = paths
        try paths.prepare()
        if let data = try? Data(contentsOf: paths.syncState), let s = try? JSONDecoder().decode(SyncState.self, from: data) {
            state = s
        } else {
            state = SyncState()
        }
    }

    // MARK: Lecture

    func read(_ id: String) -> Data? {
        lock.withLock { try? Data(contentsOf: url(for: id)) }
    }

    func ids(prefix: String) -> [String] {
        let base = paths.records
        let start = prefix.split(separator: "/").first.map { base.appendingPathComponent(String($0)) } ?? base
        guard let walker = fm.enumerator(at: start, includingPropertiesForKeys: nil) else { return [] }
        let rootPath = base.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        var found: [String] = []
        for case let file as URL in walker where file.pathExtension == "json" {
            let path = file.standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix(rootPath) else { continue }
            let id = String(path.dropFirst(rootPath.count).dropLast(5))
            if id.hasPrefix(prefix) { found.append(id) }
        }
        return found.sorted()
    }

    // MARK: Écriture

    func write(_ id: String, _ body: Data, origin: Origin = .local) throws {
        try lock.withLock {
            let target = url(for: id)
            if origin == .local {
                if let current = try? Data(contentsOf: target), current == body { return }
                try markDirty(id)
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: target, options: .atomic)
        }
    }

    func delete(_ id: String, origin: Origin = .local) throws {
        try lock.withLock {
            let target = url(for: id)
            let known = state.seq[id] != nil
            if origin == .local {
                guard fm.fileExists(atPath: target.path) || known else { return }
                if known { try markDirty(id) } else { try? fm.removeItem(at: dirtyURL(for: id)) }
            }
            try? fm.removeItem(at: target)
        }
    }

    // MARK: Synchronisation

    var syncState: SyncState { lock.withLock { state } }

    /// Changer de serveur : tout est à renvoyer, rien n'est perdu.
    func rebind(to server: String) throws {
        let everything = ids(prefix: "")
        try lock.withLock {
            guard state.server != server else { return }
            state = SyncState(server: server)
            try? fm.removeItem(at: paths.dirty)
            try fm.createDirectory(at: paths.dirty, withIntermediateDirectories: true)
            for id in everything { try markDirty(id) }
            try saveState()
        }
    }

    func pending(limit: Int = .max) -> [Pending] {
        lock.withLock {
            let names = ((try? fm.contentsOfDirectory(atPath: paths.dirty.path)) ?? []).sorted()
            return names.prefix(limit).map { name in
                let id = Self.unescape(name)
                let base = try? Data(contentsOf: paths.dirty.appendingPathComponent(name))
                return Pending(id: id, body: try? Data(contentsOf: url(for: id)),
                               base: (base?.isEmpty ?? true) ? nil : base, seq: state.seq[id] ?? 0)
            }
        }
    }

    var pendingCount: Int { ((try? fm.contentsOfDirectory(atPath: paths.dirty.path)) ?? []).count }

    /// Le serveur a accepté cette version. Si la fiche a rechangé entre-temps, elle reste à envoyer.
    func acknowledge(_ id: String, pushed: Data?, seq: Int) throws {
        try lock.withLock {
            state.seq[id] = seq
            let current = try? Data(contentsOf: url(for: id))
            if current == pushed {
                try? fm.removeItem(at: dirtyURL(for: id))
                if pushed == nil { state.seq[id] = nil }
            } else {
                try (pushed ?? Data()).write(to: dirtyURL(for: id), options: .atomic)
            }
        }
    }

    /// Applique une version venue du serveur. `merge` est appelé si la fiche a aussi changé ici.
    /// - Returns: `true` si le contenu local a changé.
    @discardableResult
    func applyRemote(_ id: String, body: Data?, seq: Int,
                     merge: (_ base: Data?, _ local: Data?, _ remote: Data?) -> Data?) throws -> Bool {
        try lock.withLock {
            let target = url(for: id)
            let local = try? Data(contentsOf: target)
            let marker = dirtyURL(for: id)
            let isDirty = fm.fileExists(atPath: marker.path)
            state.seq[id] = body == nil && !isDirty ? nil : seq

            guard isDirty else {
                if local == body { return false }
                try store(body, at: target)
                return true
            }
            let savedBase = try? Data(contentsOf: marker)
            let base = (savedBase?.isEmpty ?? true) ? nil : savedBase
            if local == body {
                try? fm.removeItem(at: marker)
                if body == nil { state.seq[id] = nil }
                return false
            }
            let merged = merge(base, local, body)
            if merged == body {
                try? fm.removeItem(at: marker)
                if body == nil { state.seq[id] = nil }
            } else {
                try (body ?? Data()).write(to: marker, options: .atomic)
            }
            if merged == local { return false }
            try store(merged, at: target)
            return true
        }
    }

    func setCursor(_ cursor: Int) throws {
        try lock.withLock {
            state.cursor = cursor
            try saveState()
        }
    }

    func flush() throws { try lock.withLock { try saveState() } }

    // MARK: Détails

    private func store(_ body: Data?, at target: URL) throws {
        if let body {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: target, options: .atomic)
        } else {
            try? fm.removeItem(at: target)
        }
    }

    private func markDirty(_ id: String) throws {
        let marker = dirtyURL(for: id)
        guard !fm.fileExists(atPath: marker.path) else { return }
        // Pas encore connue du serveur : pas de base.
        let base = state.seq[id] != nil ? ((try? Data(contentsOf: url(for: id))) ?? Data()) : Data()
        try base.write(to: marker, options: .atomic)
    }

    private func saveState() throws {
        try JSONEncoder().encode(state).write(to: paths.syncState, options: .atomic)
    }

    private func url(for id: String) -> URL { paths.records.appendingPathComponent(id + ".json") }
    private func dirtyURL(for id: String) -> URL { paths.dirty.appendingPathComponent(Self.escape(id)) }
    private static func escape(_ id: String) -> String { id.replacingOccurrences(of: "/", with: "~") }
    private static func unescape(_ name: String) -> String { name.replacingOccurrences(of: "~", with: "/") }
}

/// Les fichiers (PDF, audio), rangés par empreinte : un même fichier n'est jamais stocké deux fois.
struct BlobStore: Sendable {
    let directory: URL

    func url(_ ref: FileRef) -> URL { directory.appendingPathComponent("\(ref.hash).\(ref.ext)") }

    func contains(_ ref: FileRef) -> Bool { FileManager.default.fileExists(atPath: url(ref).path) }

    /// Copie un fichier dans la réserve et renvoie sa référence.
    func add(fileAt source: URL, ext: String? = nil) throws -> FileRef {
        let hash = try Digest.sha256(fileAt: source)
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        let ref = FileRef(hash: hash, ext: Self.safeExtension(ext ?? source.pathExtension), size: size)
        if !contains(ref) {
            let temporary = directory.appendingPathComponent(UUID().uuidString + ".tmp")
            try FileManager.default.copyItem(at: source, to: temporary)
            try FileManager.default.moveItem(at: temporary, to: url(ref))
        }
        return ref
    }

    func add(_ data: Data, ext: String) throws -> FileRef {
        let ref = FileRef(hash: Digest.sha256(data), ext: Self.safeExtension(ext), size: data.count)
        if !contains(ref) { try data.write(to: url(ref), options: .atomic) }
        return ref
    }

    func remove(_ ref: FileRef) { try? FileManager.default.removeItem(at: url(ref)) }

    static func safeExtension(_ ext: String) -> String {
        let clean = ext.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return clean.isEmpty ? "bin" : String(clean.prefix(8))
    }
}
