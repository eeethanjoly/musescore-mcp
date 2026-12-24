import Foundation
import Observation
import UIKit

/// Pilote la synchronisation : quand la lancer, quoi afficher, quoi faire en cas d'erreur.
@MainActor @Observable
final class SyncController {
    enum Status: Equatable { case off, idle, working(String), failed(String) }

    private(set) var status: Status = .off
    private(set) var account: SyncAccount?
    private(set) var lastSync: Date?
    private(set) var waitingFiles = 0

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var engine: SyncEngine?
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var regular: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored var onChange: ([String]) -> Void = { _ in }

    private static let accountKey = "synchro.compte"
    private static let dateKey = "synchro.date"

    init(library: Library, defaults: UserDefaults = .standard) {
        self.library = library
        self.defaults = defaults
        lastSync = defaults.object(forKey: Self.dateKey) as? Date
        if let data = defaults.data(forKey: Self.accountKey), let saved = try? JSONDecoder().decode(SyncAccount.self, from: data) {
            configure(saved)
        }
    }

    var isOn: Bool { account != nil }
    var pending: Int { library.store.pendingCount }

    // MARK: Compte

    private func configure(_ new: SyncAccount) {
        account = new
        status = .idle
        engine = SyncEngine(store: library.store, blobs: library.blobs, transport: CloudflareTransport(account: new), mergeInk: InkRenderer.merge)
    }

    /// Premier appareil : crée la bibliothèque sur le serveur.
    func create(server text: String) async throws {
        guard let server = SyncAccount.normalizedServer(text) else { throw SyncFailure.badAddress }
        let made = try await CloudflareTransport.createLibrary(server: server, ownerKey: nil, name: UIDevice.current.name)
        try join(made)
    }

    /// Un autre appareil : rejoint une bibliothèque existante.
    func join(_ new: SyncAccount) throws {
        try library.store.rebind(to: new.server.absoluteString + "#" + Digest.sha256(Data(new.key.utf8)).prefix(16))
        defaults.set(try JSONEncoder().encode(new), forKey: Self.accountKey)
        configure(new)
        syncNow()
    }

    /// Ouvre une bibliothèque séparée pour un proche, sur le même serveur.
    func invite(name: String) async throws -> SyncAccount {
        guard let account else { throw SyncFailure.notConfigured }
        return try await CloudflareTransport.createLibrary(server: account.server, ownerKey: account.key, name: name)
    }

    /// Cet appareil arrête de se synchroniser. Ses partitions restent.
    func leave() {
        running?.cancel()
        defaults.removeObject(forKey: Self.accountKey)
        account = nil
        engine = nil
        status = .off
    }

    // MARK: Déclenchement

    func start() {
        syncNow()
        regular?.cancel()
        regular = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(45))
                guard !Task.isCancelled else { return }
                self?.syncNow()
            }
        }
    }

    func pause() { regular?.cancel() }

    /// Après une modification : on laisse finir le geste, puis on envoie.
    func syncSoon() {
        guard isOn else { return }
        soon?.cancel()
        soon = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.syncNow()
        }
    }

    func syncNow() {
        guard let engine else { return }
        guard running == nil else { again = true; return }
        running = Task { [weak self] in
            await self?.run(engine)
            self?.running = nil
            if self?.again == true { self?.again = false; self?.syncNow() }
        }
    }

    private func run(_ engine: SyncEngine) async {
        if case .failed = status {} else { status = .working("Synchronisation…") }
        do {
            let report = try await engine.sync { message in
                Task { @MainActor [weak self] in
                    if let self, case .working = self.status { self.status = .working(message) }
                }
            }
            if !report.changed.isEmpty {
                library.reload(report.changed)
                onChange(report.changed)
            }
            waitingFiles = report.waitingFiles
            lastSync = Date()
            defaults.set(lastSync, forKey: Self.dateKey)
            if isOn { status = .idle }
        } catch is CancellationError {
            if isOn { status = .idle }
        } catch let error as URLError {
            status = .failed(error.code == .notConnectedToInternet || error.code == .dataNotAllowed
                ? "Hors ligne. Tes changements partiront au retour du réseau."
                : "Le serveur ne répond pas. Nouvel essai dans un moment.")
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    /// Télécharge un fichier tout de suite (partition qu'on vient d'ouvrir).
    func fetch(_ ref: FileRef) async throws {
        guard let engine else { throw SyncFailure.notConfigured }
        try await engine.fetch(ref)
    }
}
