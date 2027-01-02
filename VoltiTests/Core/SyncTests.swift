import Foundation
import Testing
@testable import Volti
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Un serveur en mémoire, avec les mêmes règles que le vrai.
actor FakeServer {
    var records: [String: (seq: Int, body: String?)] = [:]
    var files: [String: Data] = [:]
    var seq = 0
    var failNextPush = false

    func changes(since: Int, limit: Int = 3) -> ChangePage {
        let all = records.filter { $0.value.seq > since }.sorted { $0.value.seq < $1.value.seq }
        let page = all.prefix(limit).map { RemoteChange(id: $0.key, seq: $0.value.seq, body: $0.value.body) }
        return ChangePage(changes: page, cursor: page.last?.seq ?? since, more: all.count > limit)
    }

    func push(_ changes: [OutgoingChange]) throws -> PushResult {
        if failNextPush { failNextPush = false; throw URLError(.networkConnectionLost) }
        var r = PushResult(accepted: [], conflicts: [])
        for c in changes {
            if let known = records[c.id], known.body != nil, known.seq != c.base { r.conflicts.append(c.id); continue }
            seq += 1
            records[c.id] = (seq, c.body)
            r.accepted.append(.init(id: c.id, seq: seq))
        }
        return r
    }

    func has(_ h: String) -> Bool { files[h] != nil }
    func put(_ h: String, _ d: Data) { files[h] = d }
    func get(_ h: String) -> Data? { files[h] }
    func arm() { failNextPush = true }
}

struct FakeTransport: SyncTransport {
    let server: FakeServer
    func changes(since cursor: Int) async throws -> ChangePage { await server.changes(since: cursor) }
    func push(_ changes: [OutgoingChange]) async throws -> PushResult { try await server.push(changes) }
    func missingBlobs(_ hashes: [String]) async throws -> Set<String> {
        var m = Set<String>()
        for h in hashes where await !server.has(h) { m.insert(h) }
        return m
    }
    func uploadBlob(_ ref: FileRef, from file: URL) async throws { await server.put(ref.hash, try Data(contentsOf: file)) }
    func downloadBlob(_ ref: FileRef, to file: URL) async throws {
        guard let d = await server.get(ref.hash) else { throw SyncFailure.server(404, "") }
        try d.write(to: file)
    }
}

/// Un iPad de test : son dossier, ses fiches, sa synchronisation.
final class Device {
    let store: RecordStore
    let blobs: BlobStore
    let engine: SyncEngine
    let root: URL

    init(_ transport: SyncTransport) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("volti-test-" + UUID().uuidString)
        let paths = LibraryPaths(root: root)
        store = try RecordStore(paths: paths)
        blobs = BlobStore(directory: paths.blobs)
        engine = SyncEngine(store: store, blobs: blobs, transport: transport)
        try store.rebind(to: "test")
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    func save(_ s: Score) throws { try store.write(RecordID.score(s.id), JSONEncoder.volti.encode(s)) }
    func score(_ id: UUID) -> Score? { store.read(RecordID.score(id)).flatMap { try? JSONDecoder.volti.decode(Score.self, from: $0) } }
    func newScore(_ title: String, bytes: Int = 5000) throws -> Score {
        let ref = try blobs.add(Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ title.count) }) + Data(title.utf8), ext: "pdf")
        var s = Score(title: title, addedAt: Date(timeIntervalSince1970: 1_766_000_000), file: ref)
        s.reconcilePages(pdfPageCount: 3)
        try save(s)
        return s
    }
}

@Suite("Synchronisation", .serialized)
struct SyncTests {
    /// Le faux serveur, et le vrai quand `VOLTI_SERVER` est défini (serveur local de Cloudflare).
    static func transports() async throws -> [SyncTransport] {
        var list: [SyncTransport] = [FakeTransport(server: FakeServer())]
        if let address = ProcessInfo.processInfo.environment["VOLTI_SERVER"], let owner = ProcessInfo.processInfo.environment["VOLTI_KEY"],
           let url = URL(string: address) {
            list.append(CloudflareTransport(account: try await CloudflareTransport.createLibrary(server: url, ownerKey: owner, name: "Essai")))
        }
        return list
    }

    @Test("une partition ajoutée ici apparaît là-bas, fichier compris") func unePartitionAjouteeIciApparaitLaBasFichierCompris() async throws {
        for t in try await Self.transports() {
            let a = try Device(t), b = try Device(t)
            let s = try a.newScore("Prélude")
            let sent = try await a.engine.sync()
            #expect(sent.pushed == 1 && sent.uploadedFiles == 1)
            let got = try await b.engine.sync()
            #expect(got.changed == [RecordID.score(s.id)] && got.downloadedFiles == 1)
            #expect(b.score(s.id) == s)
            #expect(b.blobs.contains(s.file))
            #expect(a.store.pendingCount == 0 && b.store.pendingCount == 0)
            // Rien de neuf : rien ne bouge.
            #expect(try await a.engine.sync() == SyncReport())
            #expect(try await b.engine.sync() == SyncReport())
        }
    }

    @Test("deux modifications différentes hors ligne sont gardées toutes les deux") func deuxModificationsDifferentesHorsLigneSontGardeesToutesLesDeux() async throws {
        for t in try await Self.transports() {
            let a = try Device(t), b = try Device(t)
            var s = try a.newScore("Sonate")
            _ = try await a.engine.sync(); _ = try await b.engine.sync()
            s.title = "Sonate au clair de lune"; try a.save(s)
            var o = try #require(b.score(s.id)); o.composer = "Beethoven"; o.rating = 5; try b.save(o)
            _ = try await a.engine.sync(); _ = try await b.engine.sync(); _ = try await a.engine.sync()
            for d in [a, b] {
                let r = try #require(d.score(s.id))
                #expect(r.title == "Sonate au clair de lune" && r.composer == "Beethoven" && r.rating == 5)
            }
        }
    }

    @Test("le même champ changé des deux côtés : tout le monde finit d'accord") func leMemeChampChangeDesDeuxCotesToutLeMondeFinitDAccord() async throws {
        for t in try await Self.transports() {
            let a = try Device(t), b = try Device(t)
            var s = try a.newScore("X")
            _ = try await a.engine.sync(); _ = try await b.engine.sync()
            s.title = "Version A"; try a.save(s)
            var o = try #require(b.score(s.id)); o.title = "Version B"; try b.save(o)
            _ = try await a.engine.sync(); _ = try await b.engine.sync(); _ = try await a.engine.sync()
            #expect(a.score(s.id)?.title == b.score(s.id)?.title)
            #expect(b.score(s.id)?.title == "Version B")
        }
    }

    @Test("suppression, puis suppression contre modification") func suppressionPuisSuppressionContreModification() async throws {
        for t in try await Self.transports() {
            let a = try Device(t), b = try Device(t)
            let s = try a.newScore("À jeter"), k = try a.newScore("À garder")
            _ = try await a.engine.sync(); _ = try await b.engine.sync()
            try a.store.delete(RecordID.score(s.id))
            _ = try await a.engine.sync(); _ = try await b.engine.sync()
            #expect(b.score(s.id) == nil && b.score(k.id) != nil)
            // A supprime pendant que B travaille dessus : le travail de B n'est pas perdu.
            try a.store.delete(RecordID.score(k.id))
            var o = try #require(b.score(k.id)); o.notes = "Doigtés revus"; try b.save(o)
            _ = try await a.engine.sync(); _ = try await b.engine.sync(); _ = try await a.engine.sync()
            #expect(a.score(k.id)?.notes == "Doigtés revus")
            #expect(b.score(k.id)?.notes == "Doigtés revus")
            #expect(a.store.pendingCount == 0 && b.store.pendingCount == 0)
        }
    }

    @Test("une fiche supprimée peut revenir avec le même identifiant") func uneFicheSupprimeePeutRevenirAvecLeMemeIdentifiant() async throws {
        for t in try await Self.transports() {
            let a = try Device(t), b = try Device(t)
            let id = RecordID.ink(score: UUID(), page: UUID(), layer: UUID())
            try a.store.write(id, Data(#"{"stamps":[],"ink":""}"#.utf8)); _ = try await a.engine.sync()
            try a.store.delete(id); _ = try await a.engine.sync(); _ = try await b.engine.sync()
            #expect(b.store.read(id) == nil)
            try a.store.write(id, Data(#"{"stamps":[],"ink":"AAAA"}"#.utf8)); _ = try await a.engine.sync(); _ = try await b.engine.sync()
            #expect(b.store.read(id) == a.store.read(id) && b.store.read(id) != nil)
        }
    }

    @Test("une page très chargée passe quand même") func unePageTresChargeePasseQuandMeme() async throws {
        for t in try await Self.transports() {
            let a = try Device(t), b = try Device(t)
            let id = RecordID.ink(score: UUID(), page: UUID(), layer: UUID())
            let big = Data(("{\"ink\":\"" + String(repeating: "Zm9v", count: 600_000) + "\",\"stamps\":[]}").utf8)
            try a.store.write(id, big)
            _ = try await a.engine.sync(); _ = try await b.engine.sync()
            #expect(b.store.read(id) == big)
        }
    }

    @Test("beaucoup de fiches d'un coup") func beaucoupDeFichesDUnCoup() async throws {
        for t in try await Self.transports() {
            let a = try Device(t), b = try Device(t)
            for i in 0..<130 { try a.store.write(RecordID.setlist(UUID()), Data("{\"title\":\"\(i)\"}".utf8)) }
            _ = try await a.engine.sync(); _ = try await b.engine.sync()
            #expect(b.store.ids(prefix: "setlist/") == a.store.ids(prefix: "setlist/"))
            #expect(b.store.ids(prefix: "setlist/").count == 130)
        }
    }

    @Test("coupure réseau : rien n'est perdu, ça repart") func coupureReseauRienNEstPerduCaRepart() async throws {
        let server = FakeServer()
        let a = try Device(FakeTransport(server: server)), b = try Device(FakeTransport(server: server))
        let s = try a.newScore("Coupure")
        await server.arm()
        await #expect(throws: (any Error).self) { try await a.engine.sync() }
        #expect(a.store.pendingCount == 1)
        _ = try await a.engine.sync(); _ = try await b.engine.sync()
        #expect(b.score(s.id) == s)
    }

    @Test("un fichier abîmé pendant le transfert est refusé") func unFichierAbimePendantLeTransfertEstRefuse() async throws {
        let server = FakeServer()
        let a = try Device(FakeTransport(server: server)), b = try Device(FakeTransport(server: server))
        let s = try a.newScore("Abîmé")
        _ = try await a.engine.sync()
        await server.put(s.file.hash, Data("n'importe quoi".utf8))
        let r = try await b.engine.sync()
        #expect(r.waitingFiles == 1 && !b.blobs.contains(s.file))
        #expect(b.score(s.id)?.title == "Abîmé")
    }

    @Test("changer de serveur renvoie tout") func changerDeServeurRenvoieTout() async throws {
        let first = FakeServer(), second = FakeServer()
        let a = try Device(FakeTransport(server: first))
        let s = try a.newScore("Déménagement")
        _ = try await a.engine.sync()
        try a.store.rebind(to: "autre")
        let engine = SyncEngine(store: a.store, blobs: a.blobs, transport: FakeTransport(server: second))
        #expect(try await engine.sync().pushed == 1)
        let b = try Device(FakeTransport(server: second))
        _ = try await b.engine.sync()
        #expect(b.score(s.id) == s && b.blobs.contains(s.file))
    }

    @Test("adresses et codes d'invitation") func adressesEtCodesDInvitation() throws {
        #expect(SyncAccount.normalizedServer("volti.moi.workers.dev/")?.absoluteString == "https://volti.moi.workers.dev")
        #expect(SyncAccount.normalizedServer("http://exemple.fr") == nil)
        #expect(SyncAccount.normalizedServer("http://localhost:8787")?.absoluteString == "http://localhost:8787")
        #expect(SyncAccount.normalizedServer("pas une adresse") == nil)
        let account = SyncAccount(server: try #require(URL(string: "https://volti.moi.workers.dev")), key: "0123456789abcdef0123")
        #expect(SyncAccount(pairing: account.pairingURL) == account)
        #expect(SyncAccount(pairing: try #require(URL(string: "volti://synchro?serveur=x"))) == nil)
        #expect(account.dropPageURL.absoluteString == "https://volti.moi.workers.dev/#cle=0123456789abcdef0123")
    }

    @Test("identifiants acceptés", arguments: ["score/abc-1", "ink/a/b/c", "stamp/abc"]) func identifiantsAcceptes(id: String) { #expect(RecordID.isValid(id)) }
    @Test("identifiants refusés", arguments: ["", "score/", "../x", "score/../../x", "photo/1", "score/A", "score//a"])
    func identifiantsRefuses(id: String) { #expect(!RecordID.isValid(id)) }
}

@Suite("Dépôt en Wi-Fi")
struct HTTPTests {
    @Test("une requête complète, avec accents et corps") func complete() throws {
        let head = "PUT /depot?code=0421&nom=Pr%C3%A9lude%20n%C2%B01.pdf HTTP/1.1\r\nHost: 192.168.1.20:8080\r\nContent-Length: 5\r\n\r\n"
        let data = Data(head.utf8) + Data("%PDF-".utf8)
        guard case let .request(r, length) = HTTPRequest.parse(data) else { Issue.record("illisible"); return }
        #expect(r.method == "PUT" && r.path == "/depot")
        #expect(r.query == ["code": "0421", "nom": "Prélude n°1.pdf"])
        #expect(r.contentLength == 5 && length == head.utf8.count)
        // Le même contenu dans une tranche décalée : les indices ne doivent pas tromper.
        let shifted = (Data([1, 2, 3]) + data).dropFirst(3)
        guard case let .request(_, again) = HTTPRequest.parse(shifted) else { Issue.record("illisible"); return }
        #expect(again == length)
    }

    @Test("requêtes coupées ou malformées") func broken() {
        #expect(HTTPRequest.parse(Data("GET / HT".utf8)) == .incomplete)
        #expect(HTTPRequest.parse(Data("n'importe quoi\r\n\r\n".utf8)) == .invalid)
        #expect(HTTPRequest.parse(Data("GET / HTTP/1.1\r\nsans deux points\r\n\r\n".utf8)) == .invalid)
        #expect(HTTPRequest.parse(Data(repeating: 65, count: 20_000)) == .invalid)
    }
}

@Test("une fiche relue du disque est exactement la même") func storableDates() throws {
    let file = FileRef(hash: String(repeating: "0", count: 64), ext: "pdf", size: 1)
    for i in 0..<2000 {
        let score = Score(title: "Étude", addedAt: Date(timeIntervalSince1970: 1_797_000_000 + Double(i) * 1234.567891), file: file)
        #expect(try JSONDecoder.volti.decode(Score.self, from: JSONEncoder.volti.encode(score)) == score)
    }
}
