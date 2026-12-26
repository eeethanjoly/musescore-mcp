import SwiftUI

/// Envoyer des PDF depuis un PC ou un Mac, en Wi-Fi, sans rien installer.
struct ComputerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var drop = WiFiDrop()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    switch drop.state {
                    case let .ready(address):
                        step(1, "Sur l'ordinateur, ouvre cette adresse dans un navigateur") {
                            Text(address).font(.system(.title3, design: .monospaced, weight: .semibold)).textSelection(.enabled).minimumScaleFactor(0.6).lineLimit(1)
                        }
                        step(2, "Entre ce code") {
                            Text(drop.code).font(.system(.largeTitle, design: .monospaced, weight: .bold)).kerning(6).foregroundStyle(Color.crayonBleu)
                                .accessibilityLabel(drop.code.map(String.init).joined(separator: " "))
                        }
                        step(3, "Glisse tes PDF dans la page") { EmptyView() }
                    case let .failed(message):
                        Label(message, systemImage: "wifi.exclamationmark").foregroundStyle(Color.crayonRouge)
                        Button("Réessayer") { drop.stop(); drop.start() }
                    case .off, .starting:
                        HStack { ProgressView(); Text("Ouverture du partage…") }
                    }
                } header: { Text("En Wi-Fi") } footer: {
                    Text("L'ordinateur et l'iPad doivent être sur le même Wi-Fi. Garde cet écran ouvert pendant l'envoi.")
                }
                if !drop.received.isEmpty {
                    Section("Reçus") { ForEach(Array(drop.received.enumerated()), id: \.offset) { _, name in Label(name, systemImage: "checkmark.circle.fill") } }
                }
                if let account = app.sync.account {
                    Section {
                        LabeledContent("Adresse") { Text(account.server.absoluteString).textSelection(.enabled) }
                        ShareLink("Envoyer le lien à mon ordinateur", item: account.dropPageURL)
                    } header: { Text("De n'importe où") } footer: {
                        Text("Avec la synchronisation, tu peux aussi déposer des PDF sur cette page sans être sur le même Wi-Fi. Le lien contient la clé de ta bibliothèque : garde-le pour toi.")
                    }
                }
                Section {
                    Text("Branche l'iPad, ouvre **Appareils Apple** (ou iTunes) sur Windows, choisis Volti dans le partage de fichiers et dépose tes PDF. Ils seront rangés à la prochaine ouverture de Volti.")
                        .font(.subheadline)
                } header: { Text("Par câble USB") }
            }
            .navigationTitle("Depuis un ordinateur")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Terminé") { dismiss() } } }
        }
        .onAppear {
            drop.onFile = { url, name in
                do {
                    return switch try await Importer(library: app.library).take(url, name: name) {
                    case .added: "Reçu"
                    case .updated: "Mis à jour, annotations gardées"
                    case .known: "Déjà dans ta bibliothèque"
                    }
                } catch { return error.localizedDescription }
            }
            drop.start()
        }
        .onDisappear { drop.stop() }
    }

    private func step(_ n: Int, _ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(n)").font(.engraved(.title2)).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                content()
            }
        }
        .padding(.vertical, 4)
    }
}
