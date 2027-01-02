import Foundation
import Testing
import UIKit
@testable import Volti

/// Deux iPad complets (bibliothèque, lecteur, synchronisation) reliés au vrai serveur, qui tourne en local sur le Mac.
@MainActor @Suite("Deux iPad et un serveur", .serialized, .enabled(if: ProcessInfo.processInfo.environment["VOLTI_SERVER"] != nil))
struct TwoPadsTests {
    func pad() throws -> AppModel {
        try AppModel(root: try Fixture.folder(), defaults: try #require(UserDefaults(suiteName: "volti.test.\(UUID())")))
    }

    /// Synchronise jusqu'à ce que tout soit parti et que la condition soit vraie.
    func settle(_ app: AppModel, _ what: String, until done: () -> Bool = { true }) async throws {
        for _ in 0..<150 {
            app.sync.syncNow()
            try await Task.sleep(for: .milliseconds(200))
            if case let .failed(message) = app.sync.status { Issue.record("\(what) : \(message)"); return }
            if app.sync.status == .idle, app.sync.pending == 0, app.sync.waitingFiles == 0, done() { return }
        }
        Issue.record("\(what) : rien au bout de trente secondes")
    }

    func account() async throws -> SyncAccount {
        let environment = ProcessInfo.processInfo.environment
        return try await CloudflareTransport.createLibrary(server: try #require(environment["VOLTI_SERVER"].flatMap(URL.init)), ownerKey: try #require(environment["VOLTI_KEY"]), name: "Deux iPad")
    }

    @Test("le lien d'invitation apporte tout, puis chacun voit ce que fait l'autre") func share() async throws {
        let a = try pad(), b = try pad()
        try a.sync.join(try await account())
        let id = try #require(try await Importer(library: a.library).add(try Fixture.pdf(pages: 3), name: "Satie - Gnossienne.pdf"))
        let score = try #require(a.library.scores[id]), page = score.pages[1].id, layer = try #require(score.layers.first?.id)
        func mark(_ x: Double) -> Stamp { Stamp(kind: .glyph("\u{E520}"), x: x * 300, y: 200, size: 20) }
        let one = mark(0.2), two = mark(0.8)
        a.library.save(LayerContent(stamps: [one]), score: id, page: page, layer: layer)
        let list = Setlist(title: "Concert", entries: [SetlistEntry(score: id)])
        a.library.save(list)
        let drawn = CustomStamp(key: "forme", size: 30)
        a.library.save(drawn)
        try await settle(a, "premier envoi")

        // Le second iPad ouvre le lien du code QR, accepte, et trouve tout.
        b.open(url: try #require(a.sync.account).pairingURL)
        let invitation = try #require(b.invitation)
        try b.sync.join(invitation)
        try await settle(b, "arrivée sur le second iPad") { b.library.scores[id].map(b.library.isAvailable) ?? false }
        let copy = try #require(b.library.scores[id])
        #expect(copy.title == "Gnossienne" && copy.composer == "Satie" && copy.pages.count == 3)
        #expect(b.library.layerContent(score: id, page: page, layer: layer).stamps.map(\.id) == [one.id])
        #expect(b.library.setlists[list.id]?.entries.count == 1)
        #expect(b.library.stamps[drawn.id]?.key == "forme", "les tampons personnels suivent aussi")
        b.open(copy)
        #expect(b.reader?.images?.document.pageCount == 3, "le PDF reçu s'ouvre")

        // Chacun change quelque chose en même temps, sur la même page.
        a.library.save(LayerContent(stamps: [one, two]), score: id, page: page, layer: layer)
        a.library.update(id) { $0.title = "Gnossienne n° 1" }
        let three = mark(0.5)
        b.library.save(LayerContent(stamps: [one, three]), score: id, page: page, layer: layer)
        b.library.update(id) { $0.key = "Fa mineur" }
        try await settle(a, "changements du premier")
        try await settle(b, "changements du second") { b.library.scores[id]?.title == "Gnossienne n° 1" }
        try await settle(a, "retour au premier") { a.library.scores[id]?.key == "Fa mineur" }
        for app in [a, b] {
            #expect(app.library.scores[id]?.title == "Gnossienne n° 1" && app.library.scores[id]?.key == "Fa mineur")
            #expect(Set(app.library.layerContent(score: id, page: page, layer: layer).stamps.map(\.id)) == [one.id, two.id, three.id], "aucune annotation perdue")
        }
        #expect(b.reader?.score?.title == "Gnossienne n° 1", "le lecteur ouvert suit")
        b.reader?.close()

        // La corbeille est commune ; restaurer d'un côté restaure de l'autre.
        a.library.delete(scores: [id])
        a.library.delete(stamp: drawn.id)
        try await settle(a, "corbeille")
        try await settle(b, "corbeille reçue") { b.library.trash[id] != nil && b.library.stamps.isEmpty }
        b.library.restore([id])
        try await settle(b, "restauration")
        try await settle(a, "restauration reçue") { a.library.scores[id] != nil }
        #expect(a.library.scores[id].map(a.library.isAvailable) == true)
        #expect(a.library.layerContent(score: id, page: page, layer: layer).stamps.count == 3)
    }
}

@MainActor @Suite("Grandes bibliothèques", .serialized)
struct BigLibraryTests {
    func timed<T>(_ what: String, _ work: () async throws -> T) async rethrows -> (T, Double) {
        let start = ContinuousClock.now
        let value = try await work()
        let d = (ContinuousClock.now - start).components
        let seconds = Double(d.seconds) + Double(d.attoseconds) / 1e18
        Fixture.note("\(what) : \(String(format: "%.2f", seconds)) s")
        return (value, seconds)
    }

    @Test("un recueil de 600 pages s'importe, s'ouvre et se feuillette") func bigBook() async throws {
        let app = try AppModel(root: try Fixture.folder(), defaults: try #require(UserDefaults(suiteName: "volti.test.\(UUID())")))
        let pdf = try Fixture.pdf(pages: 600)
        let (added, importing) = try await timed("600 pages, import") { try await Importer(library: app.library).add(pdf, name: "Real Book.pdf") }
        let score = try #require(added.flatMap { app.library.scores[$0] })
        #expect(score.pages.count == 600 && importing < 20)
        let (_, opening) = await timed("600 pages, ouverture") { app.open(score) }
        let reader = try #require(app.reader)
        #expect(opening < 3)
        reader.setLayout(.single)
        let (_, turning) = await timed("600 pages, 300 tournes") { for _ in 0..<300 { reader.turn(1) } }
        #expect(reader.position.page == 300 && turning < 10)
        // L'analyse rattrape l'endroit où l'on est, sans attendre les 300 pages d'avant.
        for _ in 0..<200 where reader.bands[score.pages[301].id] == nil { try await Task.sleep(for: .milliseconds(100)) }
        #expect(reader.bands[score.pages[301].id] != nil && reader.bands[score.pages[100].id] == nil)
        reader.close()
    }

    @Test("deux mille partitions : lancement et recherche") func manyScores() async throws {
        let root = try Fixture.folder(), library = try Library(root: root)
        let ref = try library.blobs.add(fileAt: try Fixture.pdf(), ext: "pdf")
        for i in 0..<2000 {
            var s = Score(title: "Pièce \(i)", composer: "Auteur \(i % 90)", file: ref)
            s.reconcilePages(pdfPageCount: 4)
            library.save(s)
        }
        let (again, launch) = try await timed("2 000 partitions, lancement") { try Library(root: root) }
        #expect(again.scores.count == 2000 && launch < 6)
        let (found, search) = await timed("2 000 partitions, recherche") { again.find(.all, text: "auteur 42", sort: .title) }
        #expect(!found.isEmpty && search < 1)
    }
}
