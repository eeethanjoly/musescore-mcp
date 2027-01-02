import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Ce qui circule

struct RemoteChange: Codable, Equatable, Sendable {
    var id: String
    var seq: Int
    var body: String?
}

struct ChangePage: Codable, Equatable, Sendable {
    var changes: [RemoteChange]
    var cursor: Int
    var more: Bool
}

struct OutgoingChange: Codable, Equatable, Sendable {
    var id: String
    /// Version du serveur sur laquelle cette modification s'appuie (0 = nouvelle fiche).
    var base: Int
    var body: String?
}

struct PushResult: Codable, Equatable, Sendable {
    struct Accepted: Codable, Equatable, Sendable { var id: String; var seq: Int }
    var accepted: [Accepted]
    var conflicts: [String]
}

protocol SyncTransport: Sendable {
    func changes(since cursor: Int) async throws -> ChangePage
    func push(_ changes: [OutgoingChange]) async throws -> PushResult
    func missingBlobs(_ hashes: [String]) async throws -> Set<String>
    func uploadBlob(_ ref: FileRef, from file: URL) async throws
    func downloadBlob(_ ref: FileRef, to file: URL) async throws
}

struct SyncReport: Equatable, Sendable {
    var changed: [String] = []
    var pushed = 0
    var uploadedFiles = 0
    var downloadedFiles = 0
    /// Fichiers annoncés mais pas encore disponibles (un autre appareil est en train d'envoyer).
    var waitingFiles = 0
}

enum SyncFailure: LocalizedError, Equatable {
    case notConfigured
    case unauthorized
    case server(Int, String)
    case badAddress
    case corruptedFile

    var errorDescription: String? {
        switch self {
        case .notConfigured: "La synchronisation n'est pas configurée."
        case .unauthorized: "Le serveur a refusé la clé de cette bibliothèque."
        case let .server(code, message): message.isEmpty ? "Le serveur a répondu une erreur (\(code))." : message
        case .badAddress: "L'adresse du serveur n'est pas valable."
        case .corruptedFile: "Un fichier reçu est abîmé. Il sera retéléchargé."
        }
    }
}

// MARK: - Le moteur

/// Recevoir, fusionner, envoyer. Une seule synchronisation à la fois.
actor SyncEngine {
    private let store: RecordStore
    private let blobs: BlobStore
    private let transport: SyncTransport
    private let mergeInk: @Sendable (Data?, Data?, Data?) -> Data?

    /// Faux tant que tous les fichiers annoncés ne sont pas là. Évite de relire toute la bibliothèque à chaque passage.
    private var hasAllFiles = false

    /// Au-delà de cette taille, une fiche (page très annotée) voyage comme un fichier.
    private let inlineLimit = 900_000

    init(store: RecordStore, blobs: BlobStore, transport: SyncTransport,
         mergeInk: @escaping @Sendable (Data?, Data?, Data?) -> Data? = RecordMerger.merge) {
        self.store = store
        self.blobs = blobs
        self.transport = transport
        self.mergeInk = mergeInk
    }

    func sync(progress: @Sendable (String) -> Void = { _ in }) async throws -> SyncReport {
        var report = SyncReport()
        var changed = Set<String>()
        // Un conflit se règle en recevant d'abord la version de l'autre, puis en renvoyant la fusion.
        for _ in 0..<4 {
            progress("Réception des changements…")
            changed.formUnion(try await pull())
            progress("Envoi des changements…")
            let conflicts = try await push(&report, progress: progress)
            if conflicts == 0 { break }
        }
        if !hasAllFiles || changed.contains(where: { $0.hasPrefix("score/") }) {
            hasAllFiles = false
            try await fetchFiles(&report, progress: progress)
            hasAllFiles = report.waitingFiles == 0
        }
        report.changed = changed.sorted()
        try store.flush()
        return report
    }

    private func pull() async throws -> Set<String> {
        var changed = Set<String>()
        while true {
            try Task.checkCancellation()
            let page = try await transport.changes(since: store.syncState.cursor)
            for change in page.changes where RecordID.isValid(change.id) {
                var body = change.body.map { Data($0.utf8) }
                if let data = body, let pointer = Self.pointer(in: data) {
                    body = try await loadLarge(pointer)
                }
                let merge = change.id.hasPrefix("ink/") ? mergeInk : RecordMerger.merge
                if try store.applyRemote(change.id, body: body, seq: change.seq, merge: merge) { changed.insert(change.id) }
            }
            try store.setCursor(page.cursor)
            if !page.more { return changed }
        }
    }

    private func push(_ report: inout SyncReport, progress: @Sendable (String) -> Void) async throws -> Int {
        let pending = store.pending()
        guard !pending.isEmpty else { return 0 }
        try await uploadFiles(neededBy: pending, &report, progress: progress)

        var conflicts = 0
        var batch: [(RecordStore.Pending, OutgoingChange)] = []
        var weight = 0
        func send() async throws {
            guard !batch.isEmpty else { return }
            try Task.checkCancellation()
            let result = try await transport.push(batch.map(\.1))
            let sent = Dictionary(uniqueKeysWithValues: batch.map { ($0.0.id, $0.0) })
            for ok in result.accepted {
                guard let item = sent[ok.id] else { continue }
                try store.acknowledge(ok.id, pushed: item.body, seq: ok.seq)
                report.pushed += 1
            }
            conflicts += result.conflicts.count
            batch.removeAll()
            weight = 0
        }
        for item in pending {
            var body = item.body
            if let data = body, data.count > inlineLimit { body = try await sendLarge(data) }
            let text = body.map { String(decoding: $0, as: UTF8.self) }
            batch.append((item, OutgoingChange(id: item.id, base: item.seq, body: text)))
            weight += body?.count ?? 0
            if batch.count >= 40 || weight > 1_500_000 { try await send() }
        }
        try await send()
        try store.flush()
        return conflicts
    }

    // MARK: Fichiers

    private func uploadFiles(neededBy pending: [RecordStore.Pending], _ report: inout SyncReport,
                             progress: @Sendable (String) -> Void) async throws {
        var needed: [String: FileRef] = [:]
        for item in pending where item.id.hasPrefix("score/") {
            for ref in Self.files(in: item.body) where blobs.contains(ref) { needed[ref.hash] = ref }
        }
        guard !needed.isEmpty else { return }
        var missing = Set<String>()
        let hashes = needed.keys.sorted()
        for start in stride(from: 0, to: hashes.count, by: 80) {
            missing.formUnion(try await transport.missingBlobs(Array(hashes[start..<min(start + 80, hashes.count)])))
        }
        let toSend = hashes.filter(missing.contains)
        for (index, hash) in toSend.enumerated() {
            guard let ref = needed[hash] else { continue }
            try Task.checkCancellation()
            progress("Envoi des fichiers (\(index + 1) sur \(toSend.count))…")
            try await transport.uploadBlob(ref, from: blobs.url(ref))
            report.uploadedFiles += 1
        }
    }

    private func fetchFiles(_ report: inout SyncReport, progress: @Sendable (String) -> Void) async throws {
        var wanted: [String: FileRef] = [:]
        for id in store.ids(prefix: "score/") {
            for ref in Self.files(in: store.read(id)) where !blobs.contains(ref) { wanted[ref.hash] = ref }
        }
        let list = wanted.values.sorted { $0.size < $1.size }
        for (index, ref) in list.enumerated() {
            try Task.checkCancellation()
            progress("Téléchargement (\(index + 1) sur \(list.count))…")
            do {
                try await fetch(ref)
                report.downloadedFiles += 1
            } catch SyncFailure.server(404, _) {
                report.waitingFiles += 1
            } catch SyncFailure.corruptedFile {
                report.waitingFiles += 1
            }
        }
    }

    /// Télécharge un fichier et vérifie son empreinte avant de l'accepter.
    func fetch(_ ref: FileRef) async throws {
        guard !blobs.contains(ref) else { return }
        let temporary = blobs.directory.appendingPathComponent(UUID().uuidString + ".tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try await transport.downloadBlob(ref, to: temporary)
        guard try Digest.sha256(fileAt: temporary) == ref.hash else { throw SyncFailure.corruptedFile }
        if !blobs.contains(ref) { try FileManager.default.moveItem(at: temporary, to: blobs.url(ref)) }
    }

    static func files(in body: Data?) -> [FileRef] {
        guard let body, let score = try? JSONDecoder.volti.decode(Score.self, from: body) else { return [] }
        return [score.file] + score.audio.map(\.file) + (score.kit.map { [$0] } ?? [])
    }

    // MARK: Très grosses fiches

    private struct Pointer: Codable { var large: FileRef }

    private static func pointer(in data: Data) -> FileRef? {
        guard data.count < 400, let p = try? JSONDecoder().decode(Pointer.self, from: data) else { return nil }
        return p.large
    }

    private func sendLarge(_ data: Data) async throws -> Data {
        let ref = try blobs.add(data, ext: "json")
        defer { blobs.remove(ref) }
        if try await transport.missingBlobs([ref.hash]).contains(ref.hash) {
            try await transport.uploadBlob(ref, from: blobs.url(ref))
        }
        return try JSONEncoder().encode(Pointer(large: ref))
    }

    private func loadLarge(_ ref: FileRef) async throws -> Data {
        try await fetch(ref)
        defer { blobs.remove(ref) }
        return try Data(contentsOf: blobs.url(ref))
    }
}

// MARK: - Le serveur Cloudflare

/// Adresse et clé d'une bibliothèque partagée. S'échange par un code QR.
struct SyncAccount: Codable, Equatable, Sendable {
    var server: URL
    var key: String

    /// `volti://synchro?serveur=…&cle=…`
    var pairingURL: URL {
        var c = URLComponents()
        c.scheme = "volti"
        c.host = "synchro"
        c.queryItems = [URLQueryItem(name: "serveur", value: server.absoluteString), URLQueryItem(name: "cle", value: key)]
        return c.url!
    }

    /// Page de dépôt pour le PC. La clé est après le « # » : elle n'est jamais envoyée dans l'adresse.
    var dropPageURL: URL {
        var c = URLComponents(url: server, resolvingAgainstBaseURL: false)!
        c.path = "/"
        c.fragment = "cle=\(key)"
        return c.url!
    }

    init(server: URL, key: String) {
        self.server = server
        self.key = key
    }

    init?(pairing url: URL) {
        guard url.scheme == "volti", url.host == "synchro",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let address = items.first(where: { $0.name == "serveur" })?.value,
              let server = Self.normalizedServer(address),
              let key = items.first(where: { $0.name == "cle" })?.value, key.count >= 16 else { return nil }
        self.init(server: server, key: key)
    }

    /// Accepte « volti.monnom.workers.dev » comme « https://volti.monnom.workers.dev/ ».
    static func normalizedServer(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if !t.contains("://") { t = "https://" + t }
        guard var c = URLComponents(string: t), let host = c.host, !host.isEmpty else { return nil }
        let isLocal = host == "localhost" || host == "127.0.0.1"
        guard c.scheme == "https" || (isLocal && c.scheme == "http") else { return nil }
        guard isLocal || host.contains(".") else { return nil }
        c.path = ""
        c.query = nil
        c.fragment = nil
        return c.url
    }
}

struct CloudflareTransport: SyncTransport {
    var account: SyncAccount
    var session: URLSession = .shared
    /// Workers KV accepte 25 Mo par valeur : les gros fichiers sont coupés en morceaux.
    static let partSize = 20 * 1024 * 1024

    func changes(since cursor: Int) async throws -> ChangePage {
        try await json("GET", "/v1/changes?since=\(cursor)", body: nil as Data?)
    }

    func push(_ changes: [OutgoingChange]) async throws -> PushResult {
        try await json("POST", "/v1/changes", body: try JSONEncoder().encode(["changes": changes]))
    }

    func missingBlobs(_ hashes: [String]) async throws -> Set<String> {
        let answer: [String: [String]] = try await json("POST", "/v1/files/missing", body: try JSONEncoder().encode(["hashes": hashes]))
        return Set(answer["missing"] ?? [])
    }

    func uploadBlob(_ ref: FileRef, from file: URL) async throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let parts = max(1, (ref.size + Self.partSize - 1) / Self.partSize)
        for part in 0..<parts {
            let data = try handle.read(upToCount: Self.partSize) ?? Data()
            var request = try self.request("PUT", "/v1/files/\(ref.hash)/\(part)?parts=\(parts)&size=\(ref.size)")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 300
            request.httpBody = data
            _ = try await send(request)
        }
    }

    func downloadBlob(_ ref: FileRef, to file: URL) async throws {
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let out = try FileHandle(forWritingTo: file)
        defer { try? out.close() }
        let parts = max(1, (ref.size + Self.partSize - 1) / Self.partSize)
        for part in 0..<parts {
            var request = try self.request("GET", "/v1/files/\(ref.hash)/\(part)")
            request.timeoutInterval = 300
            try out.write(contentsOf: try await send(request))
        }
    }

    /// Crée une bibliothèque. Sans clé, seul le tout premier appareil y a droit.
    static func createLibrary(server: URL, ownerKey: String?, name: String, session: URLSession = .shared) async throws -> SyncAccount {
        let transport = CloudflareTransport(account: SyncAccount(server: server, key: ownerKey ?? ""), session: session)
        let answer: [String: String] = try await transport.json("POST", "/v1/library", body: try JSONEncoder().encode(["name": name]))
        guard let key = answer["key"] else { throw SyncFailure.server(200, "Réponse inattendue du serveur.") }
        return SyncAccount(server: server, key: key)
    }

    private func request(_ method: String, _ path: String) throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: account.server) else { throw SyncFailure.badAddress }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.cachePolicy = .reloadIgnoringLocalCacheData
        if !account.key.isEmpty { r.setValue("Bearer \(account.key)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private func json<T: Decodable>(_ method: String, _ path: String, body: Data?) async throws -> T {
        var r = try request(method, path)
        r.httpBody = body
        if body != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return try JSONDecoder().decode(T.self, from: try await send(r))
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SyncFailure.server(0, "") }
        switch http.statusCode {
        case 200..<300: return data
        case 401: throw SyncFailure.unauthorized
        default:
            let message = (try? JSONDecoder().decode([String: String].self, from: data))?["error"] ?? ""
            throw SyncFailure.server(http.statusCode, message)
        }
    }
}
