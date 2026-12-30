import SwiftUI
import UniformTypeIdentifiers

struct SettingsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var share: SharePackage?
    @State private var restoring = false
    @State private var working: String?

    var body: some View {
        @Bindable var preferences = app.preferences
        NavigationStack {
            Form {
                Section {
                    NavigationLink { SyncSettings() } label: {
                        LabeledContent { Text(app.sync.isOn ? "Activée" : "Désactivée") } label: { Label("Synchronisation", systemImage: "arrow.triangle.2.circlepath") }
                    }
                    .accessibilityIdentifier("reglage-synchro")
                }
                Section("Jouer") {
                    NavigationLink { HandsFreePanel() } label: { Label("Tourner sans les mains", systemImage: "hands.and.sparkles") }
                    NavigationLink { LinkPanel() } label: { Label("Relier des iPad", systemImage: "ipad.landscape.and.ipad") }
                    NavigationLink { MIDIPanel() } label: { Label("MIDI", systemImage: "pianokeys") }
                    Toggle(isOn: $preferences.value.keepAwake) { Label("Garder l'écran allumé", systemImage: "sun.max") }
                    Toggle(isOn: $preferences.value.animateTurns) { Label("Animer les pages", systemImage: "book.pages") }
                }
                Section {
                    Toggle(isOn: $preferences.value.pencilWrites) { Label("Le stylet écrit à tout moment", systemImage: "applepencil") }
                } footer: { Text("Pendant la lecture, l'Apple Pencil annote et les doigts tournent les pages. Désactivé, il faut passer par le mode annotation.") }
                Section("Sauvegarde") {
                    Button { backup() } label: { Label(working ?? "Créer une sauvegarde…", systemImage: "externaldrive") }.disabled(working != nil)
                    Button { restoring = true } label: { Label("Restaurer une sauvegarde…", systemImage: "arrow.counterclockwise") }.disabled(working != nil)
                }
                Section("À propos") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                    LabeledContent("Partitions", value: "\(app.library.scores.count)")
                    NavigationLink("Licences") { Licences() }
                }
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } } }
        }
        .sharing($share)
        .fileImporter(isPresented: $restoring, allowedContentTypes: [UTType(filenameExtension: "tar") ?? .archive, .archive, .data]) { result in
            if case let .success(url) = result { restore(url) }
        }
        .onChange(of: app.preferences.value.face) { _, _ in app.applyFaceGesture() }
    }

    private func backup() {
        working = "Préparation…"
        Task {
            defer { working = nil }
            do { share = SharePackage(urls: [try await Backup(library: app.library).create()]) }
            catch { app.say("Sauvegarde impossible : \(error.localizedDescription)", tone: .problem) }
        }
    }

    private func restore(_ url: URL) {
        working = "Restauration…"
        Task {
            defer { working = nil }
            do {
                let n = try await Backup(library: app.library).restore(from: url)
                dismiss()
                app.say(plural(n, "partition restaurée", "partitions restaurées"), tone: .success)
            } catch { app.say(error.localizedDescription, tone: .problem) }
        }
    }
}

private struct Licences: View {
    var body: some View {
        List {
            Section("Bravura") {
                Text("Police musicale de Steinberg Media Technologies, sous licence SIL Open Font License 1.1.")
                if let url = Bundle.main.url(forResource: "Bravura-LICENCE", withExtension: "txt"), let text = try? String(contentsOf: url, encoding: .utf8) {
                    Text(text).font(.caption.monospaced())
                }
            }
            Section("Exemples") { Text("Les trois exemples sont des œuvres du domaine public, regravées pour Volti avec Verovio.") }
        }
        .navigationTitle("Licences")
    }
}

// MARK: - Tourner sans les mains

struct HandsFreePanel: View {
    @Environment(AppModel.self) private var app
    @State private var learning: PedalAction?
    @State private var lastKey: Int?

    var body: some View {
        @Bindable var preferences = app.preferences
        Form {
            Section {
                ForEach([PedalAction.next, .previous, .nextPiece, .previousPiece, .firstPage, .guide, .metronome, .playPause, .controls]) { action in
                    Button { learning = learning == action ? nil : action } label: {
                        HStack {
                            Text(action.label).foregroundStyle(Color.primary)
                            Spacer()
                            if learning == action {
                                Text("Appuie sur la pédale…").foregroundStyle(Color.crayonRouge)
                            } else {
                                Text(keys(for: action)).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button("Rétablir les réglages d'origine") { preferences.value.pedal = Preferences.defaultPedal; learning = nil }
            } header: { Text("Pédale Bluetooth") } footer: {
                Text("Associe la pédale dans Réglages, Bluetooth. Elle marche sans autre réglage. Pour changer une action, touche-la puis appuie sur la pédale.\(lastKey.map { " Dernière touche reçue : \(KeyName.of($0))." } ?? "")")
            }
            .background(KeyListener { code in
                lastKey = code
                guard let learning else { return true }
                assign(code, to: learning)
                return true
            }.frame(width: 0, height: 0))
            Section {
                if FaceTurner.isSupported {
                    Picker("Geste", selection: $preferences.value.face) { ForEach(FaceGesture.allCases, id: \.self) { Text($0.label).tag($0) } }
                    if preferences.value.face != .off {
                        HStack {
                            Text("Sensibilité")
                            Slider(value: $preferences.value.faceSensitivity, in: 0...1) { Text("Sensibilité") }.labelsHidden()
                        }
                        if app.faces.isRunning {
                            GestureMeter(left: app.faces.left, right: app.faces.right, threshold: 0.7 - 0.45 * preferences.value.faceSensitivity)
                        } else {
                            Button("Essayer") { app.faces.start(preferences.value.face, sensitivity: preferences.value.faceSensitivity) }
                        }
                        if let failure = app.faces.failure { Text(failure).foregroundStyle(Color.crayonRouge) }
                    }
                } else {
                    Text("Cet appareil ne sait pas suivre un visage.").foregroundStyle(.secondary)
                }
            } header: { Text("Gestes du visage") } footer: {
                Text("La caméra avant repère un geste tenu un instant : à droite pour avancer, à gauche pour reculer. L'image n'est ni gardée ni envoyée. La batterie se vide plus vite.")
            }
        }
        .navigationTitle("Sans les mains")
        .onChange(of: preferences.value.face) { _, new in app.faces.stop(); if new != .off { app.faces.start(new, sensitivity: preferences.value.faceSensitivity) } }
        .onChange(of: preferences.value.faceSensitivity) { _, s in app.faces.start(preferences.value.face, sensitivity: s) }
        .onDisappear { if app.reader == nil { app.faces.stop() } }
    }

    private func keys(for action: PedalAction) -> String {
        let codes = app.preferences.value.pedal.filter { $0.value == action }.keys.sorted()
        return codes.isEmpty ? "Aucune" : codes.map(KeyName.of).joined(separator: ", ")
    }

    private func assign(_ code: Int, to action: PedalAction) {
        app.preferences.value.pedal[code] = action
        learning = nil
        app.say("\(KeyName.of(code)) : \(action.label)", tone: .success)
    }
}

enum KeyName {
    static func of(_ code: Int) -> String {
        switch code {
        case 0x4F: "flèche droite"
        case 0x50: "flèche gauche"
        case 0x51: "flèche bas"
        case 0x52: "flèche haut"
        case 0x4B: "page haut"
        case 0x4E: "page bas"
        case 0x2C: "espace"
        case 0x28: "retour"
        case 0x2A: "effacement"
        case 0x2B: "tabulation"
        case 0x04...0x1D: String(UnicodeScalar(UInt8(97 + code - 0x04)))
        case 0x1E...0x26: "\(code - 0x1D)"
        case 0x27: "0"
        default: "touche \(code)"
        }
    }
}

private struct GestureMeter: View {
    let left: Double
    let right: Double
    let threshold: Double

    var body: some View {
        VStack(spacing: 8) {
            bar("Page suivante", right)
            bar("Page précédente", left)
        }
        .padding(.vertical, 4)
        .accessibilityHidden(true)
    }

    private func bar(_ title: String, _ value: Double) -> some View {
        HStack {
            Text(title).font(.subheadline).frame(width: 130, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.1))
                    Capsule().fill(value > threshold ? Color.crayonRouge : .crayonBleu).frame(width: g.size.width * min(value, 1))
                    Rectangle().fill(.primary).frame(width: 2).offset(x: g.size.width * threshold)
                }
            }
            .frame(height: 12)
        }
    }
}
