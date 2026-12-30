import CoreImage.CIFilterBuiltins
import SwiftUI

struct SyncSettings: View {
    @Environment(AppModel.self) private var app
    @State private var address = ""
    @State private var working = false
    @State private var problem: String?
    @State private var pairing: Pairing?
    @State private var inviting = false
    @State private var guest = ""
    @State private var leaving = false

    struct Pairing: Identifiable { var id: String { account.key }; var title: String; var detail: String; var account: SyncAccount }

    var body: some View {
        Form {
            if let account = app.sync.account { on(account) } else { off }
        }
        .navigationTitle("Synchronisation")
        .sheet(item: $pairing) { PairingSheet(pairing: $0) }
        .alert("Une bibliothèque pour un proche", isPresented: $inviting) {
            TextField("Son prénom", text: $guest)
            Button("Annuler", role: .cancel) {}
            Button("Créer", action: invite)
        } message: { Text("Elle sera séparée de la tienne, sur le même serveur.") }
        .alert("Arrêter la synchronisation sur cet appareil ?", isPresented: $leaving) {
            Button("Annuler", role: .cancel) {}
            Button("Arrêter", role: .destructive) { app.sync.leave() }
        } message: { Text("Tes partitions restent ici et sur tes autres appareils.") }
    }

    @ViewBuilder private var off: some View {
        Section {
            TextField("volti-synchro.ton-nom.workers.dev", text: $address)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .accessibilityIdentifier("adresse-serveur")
            Button { create() } label: { HStack { Text("Activer"); if working { Spacer(); ProgressView() } } }
                .disabled(address.isEmpty || working)
            if let problem { Text(problem).foregroundStyle(Color.crayonRouge) }
        } header: { Text("Premier appareil") } footer: {
            Text("Colle l'adresse de ton serveur Cloudflare. Le premier appareil relié en devient le propriétaire.")
        }
        Section("Appareil suivant") {
            Text("Sur l'appareil déjà synchronisé, ouvre cet écran et choisis « Relier un autre appareil ». Scanne ensuite le code avec l'app Appareil photo de celui-ci.")
        }
    }

    @ViewBuilder private func on(_ account: SyncAccount) -> some View {
        Section { SyncBadge() }
        Section {
            Button("Relier un autre appareil…", systemImage: "qrcode") {
                pairing = Pairing(title: "Relier un autre appareil", detail: "Scanne ce code avec l'app Appareil photo de l'autre iPad. Il partagera la même bibliothèque.", account: account)
            }
            ShareLink(item: account.dropPageURL) { Label("Déposer depuis un ordinateur", systemImage: "laptopcomputer") }
        } footer: {
            Text("Ces deux liens contiennent la clé de ta bibliothèque. Ne les donne qu'à quelqu'un avec qui tu veux tout partager.")
        }
        Section {
            Button("Ouvrir une bibliothèque pour un proche…", systemImage: "person.badge.plus") { guest = ""; inviting = true }
        } footer: { Text("Chacun garde ses partitions et ses annotations.") }
        Section {
            LabeledContent("Serveur", value: account.server.host() ?? "")
            LabeledContent("À envoyer", value: "\(app.sync.pending)")
            if app.sync.waitingFiles > 0 { LabeledContent("Fichiers attendus", value: "\(app.sync.waitingFiles)") }
            Button("Arrêter sur cet appareil…", role: .destructive) { leaving = true }
        }
    }

    private func create() {
        working = true
        problem = nil
        Task {
            defer { working = false }
            do {
                try await app.sync.create(server: address)
                app.say("Synchronisation activée", tone: .success)
            } catch let error as URLError {
                problem = error.code == .notConnectedToInternet ? "Pas de connexion à Internet." : "Ce serveur ne répond pas. Vérifie l'adresse."
            } catch { problem = error.localizedDescription }
        }
    }

    private func invite() {
        let name = guest.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let account = try await app.sync.invite(name: name.isEmpty ? "Proche" : name)
                pairing = Pairing(title: name.isEmpty ? "Pour un proche" : "Pour \(name)", detail: "À scanner avec l'app Appareil photo de son iPad, une fois Volti installé dessus. Ce code ne sera plus affiché ensuite.", account: account)
            } catch { app.say(error.localizedDescription, tone: .problem) }
        }
    }
}

private struct PairingSheet: View {
    @Environment(\.dismiss) private var dismiss
    let pairing: SyncSettings.Pairing

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text(pairing.detail).multilineTextAlignment(.center).foregroundStyle(.secondary)
                if let code = QRCode.image(pairing.account.pairingURL.absoluteString) {
                    Image(uiImage: code).interpolation(.none).resizable().aspectRatio(1, contentMode: .fit).frame(maxWidth: 300)
                        .padding(16).background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .accessibilityLabel("Code à scanner")
                }
                ShareLink("Envoyer le lien à la place", item: pairing.account.pairingURL)
                Spacer(minLength: 0)
            }
            .padding(24)
            .navigationTitle(pairing.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
        .presentationDetents([.large])
    }
}

enum QRCode {
    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}
