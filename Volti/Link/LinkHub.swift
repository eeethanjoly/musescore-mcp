import MultipeerConnectivity
import Observation
import SwiftUI

/// Plusieurs iPad sur la même musique, sans Internet : l'un dirige, les autres tournent avec lui.
@MainActor @Observable
final class LinkHub: NSObject {
    enum Role { case off, leading, following }
    struct Leader: Identifiable, Equatable { let id: MCPeerID; var name: String { id.displayName } }

    private(set) var role: Role = .off
    private(set) var code = ""
    private(set) var connected: [String] = []
    private(set) var leaders: [Leader] = []
    private(set) var status: String?
    /// Deux iPad côte à côte : l'autre montre la page d'après, et l'on avance de deux.
    var isSpread = false { didSet { if isSpread != oldValue, var cue = last { cue.isSpread = isSpread; announce(cue) } } }

    @ObservationIgnored var onCue: (PageCue) -> Void = { _ in }
    @ObservationIgnored var onFile: (URL, PageCue) -> Void = { _, _ in }
    /// Le PDF de la partition ouverte, si c'est bien celle qu'on demande.
    @ObservationIgnored var fileFor: (UUID) -> URL? = { _ in nil }

    @ObservationIgnored private let me: MCPeerID = {
        // Au-delà de 63 octets, le système refuse le nom.
        var name = UIDevice.current.name
        while name.utf8.count > 60 { name.removeLast() }
        return MCPeerID(displayName: name.isEmpty ? "iPad" : name)
    }()
    @ObservationIgnored private var session: MCSession?
    @ObservationIgnored private var advertiser: MCNearbyServiceAdvertiser?
    @ObservationIgnored private var browser: MCNearbyServiceBrowser?
    @ObservationIgnored private var last: PageCue?
    @ObservationIgnored private var asked: UUID?
    @ObservationIgnored private var refusals = 0
    private static let service = "volti-duo"

    // MARK: Diriger, suivre

    func lead() {
        stop()
        code = String(format: "%04d", Int.random(in: 0...9999))
        refusals = 0
        openSession()
        let a = MCNearbyServiceAdvertiser(peer: me, discoveryInfo: nil, serviceType: Self.service)
        a.delegate = self
        a.startAdvertisingPeer()
        advertiser = a
        role = .leading
    }

    func follow() {
        stop()
        openSession()
        let b = MCNearbyServiceBrowser(peer: me, serviceType: Self.service)
        b.delegate = self
        b.startBrowsingForPeers()
        browser = b
        role = .following
        status = "Recherche d'un iPad qui dirige…"
    }

    func join(_ leader: Leader, code: String) {
        guard let session, let browser else { return }
        status = "Connexion à \(leader.name)…"
        browser.invitePeer(leader.id, to: session, withContext: Data(code.utf8), timeout: 15)
    }

    func stop() {
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.disconnect()
        advertiser = nil; browser = nil; session = nil
        connected = []; leaders = []; status = nil; last = nil; asked = nil
        role = .off
    }

    private func openSession() {
        let s = MCSession(peer: me, securityIdentity: nil, encryptionPreference: .required)
        s.delegate = self
        session = s
    }

    // MARK: Messages

    func announce(_ cue: PageCue) {
        guard role == .leading else { return }
        var cue = cue
        cue.isSpread = isSpread
        last = cue
        if let session { send(.cue(cue), to: session.connectedPeers) }
    }

    /// La partition n'est pas sur cet iPad : on la demande une fois à celui qui dirige.
    func ask(for cue: PageCue) {
        guard role == .following, asked != cue.score, let session, !session.connectedPeers.isEmpty else { return }
        asked = cue.score
        status = "Réception de « \(cue.title) »…"
        send(.need(cue.score), to: session.connectedPeers)
    }

    private func send(_ message: LinkMessage, to peers: [MCPeerID]) {
        guard !peers.isEmpty, let data = try? JSONEncoder.volti.encode(message) else { return }
        try? session?.send(data, toPeers: peers, with: .reliable)
    }

    private func received(_ data: Data, from peer: MCPeerID) {
        guard data.count < 20_000, let message = try? JSONDecoder.volti.decode(LinkMessage.self, from: data) else { return }
        switch (message, role) {
        case let (.cue(cue), .following):
            last = cue
            onCue(cue)
        case let (.need(id), .leading):
            // Seulement la partition affichée : le reste de la bibliothèque ne regarde personne.
            if last?.score == id, let url = fileFor(id) { session?.sendResource(at: url, withName: id.uuidString, toPeer: peer) }
        default: break
        }
    }

    private func received(_ file: URL, named name: String) {
        guard role == .following, let cue = last, cue.score.uuidString == name, asked == cue.score else { try? FileManager.default.removeItem(at: file); return }
        status = nil
        onFile(file, cue)
        try? FileManager.default.removeItem(at: file)
    }

    private func peersChanged() {
        connected = session?.connectedPeers.map(\.displayName).sorted() ?? []
        if role == .following { status = connected.isEmpty ? "Recherche d'un iPad qui dirige…" : nil }
        // Celui qui arrive en cours de route reçoit tout de suite la bonne page.
        if role == .leading, let last { send(.cue(last), to: session?.connectedPeers ?? []) }
    }

    private func answer(_ context: Data?, _ reply: @escaping (Bool, MCSession?) -> Void) {
        let isRight = role == .leading && context == Data(code.utf8)
        reply(isRight, isRight ? session : nil)
        guard !isRight else { return }
        refusals += 1
        // Quelqu'un essaie des codes au hasard : on ferme la porte.
        if refusals >= 8 { advertiser?.stopAdvertisingPeer(); status = "Trop de mauvais codes. Arrête puis recommence pour un nouveau code." }
    }
}

extension LinkHub: MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) { Task { @MainActor in self.peersChanged() } }
    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) { Task { @MainActor in self.received(data, from: peerID) } }
    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
        guard error == nil, let localURL else { return }
        // Le fichier d'origine disparaît dès qu'on rend la main.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        guard (try? FileManager.default.copyItem(at: localURL, to: copy)) != nil else { return }
        Task { @MainActor in self.received(copy, named: resourceName) }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in self.answer(context, invitationHandler) }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        Task { @MainActor in self.status = "Autorise le réseau local pour Volti dans Réglages, puis réessaie." }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in if !self.leaders.contains(where: { $0.id == peerID }) { self.leaders.append(Leader(id: peerID)) } }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in self.leaders.removeAll { $0.id == peerID } }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor in self.status = "Autorise le réseau local pour Volti dans Réglages, puis réessaie." }
    }
}

struct LinkPanel: View {
    @Environment(AppModel.self) private var app
    @State private var joining: LinkHub.Leader?
    @State private var code = ""

    var body: some View {
        @Bindable var link = app.link
        Form {
            switch link.role {
            case .off:
                Section {
                    Button { link.lead(); app.reader?.broadcast() } label: { Label("Cet iPad dirige", systemImage: "wand.and.rays") }
                    Button { link.follow() } label: { Label("Cet iPad suit", systemImage: "arrow.triangle.turn.up.right.diamond") }
                } footer: { Text("Les iPad reliés ouvrent la même partition et tournent ensemble. Il suffit d'être dans la même pièce : pas besoin d'Internet.") }
            case .leading:
                Section {
                    LabeledContent("Code à saisir sur l'autre iPad") { Text(link.code).font(.system(.title, design: .serif, weight: .semibold)).monospacedDigit().foregroundStyle(Color.crayonBleu) }
                    ForEach(link.connected, id: \.self) { Label($0, systemImage: "ipad") }
                    if link.connected.isEmpty { Text("Sur l'autre iPad : Relier des iPad, puis « Cet iPad suit ».").foregroundStyle(.secondary) }
                }
                Section {
                    Picker("Les autres montrent", selection: $link.isSpread) {
                        Text("La même page").tag(false)
                        Text("La page suivante").tag(true)
                    }
                    .pickerStyle(.segmented)
                } footer: { Text("« La page suivante » : deux iPad côte à côte forment un livre ouvert, et chaque tourne avance de deux pages.") }
                stopButton
            case .following:
                Section {
                    if let name = link.connected.first {
                        Label("Tu suis \(name)", systemImage: "checkmark.circle.fill").foregroundStyle(Color.crayonBleu)
                    } else {
                        ForEach(link.leaders) { leader in
                            Button { code = ""; joining = leader } label: { Label(leader.name, systemImage: "ipad") }
                        }
                    }
                }
                stopButton
            }
            if let status = link.status { Section { Text(status).foregroundStyle(.secondary) } }
        }
        .navigationTitle("Relier des iPad")
        .alert("Code affiché sur l'autre iPad", isPresented: Binding(get: { joining != nil }, set: { if !$0 { joining = nil } }), presenting: joining) { leader in
            TextField("0000", text: $code).keyboardType(.numberPad)
            Button("Annuler", role: .cancel) {}
            Button("Relier") { app.link.join(leader, code: code.trimmingCharacters(in: .whitespaces)) }
        }
    }

    private var stopButton: some View { Section { Button("Arrêter", role: .destructive) { app.link.stop() } } }
}
