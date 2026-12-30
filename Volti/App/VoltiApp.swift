import CoreSpotlight
import SwiftUI

@main
struct VoltiApp: App {
    @State private var boot = Boot()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                switch boot.result {
                case let .success(app): MainWindow().environment(app)
                case let .failure(error): StartFailure(message: error.localizedDescription)
                }
            }
            .tint(.crayonBleu)
        }
        WindowGroup("Partition", id: SecondWindow.id, for: UUID.self) { $score in
            if case let .success(app) = boot.result { SecondWindow(score: score).environment(app).tint(.crayonBleu) }
        }
        .onChange(of: phase) { _, new in
            guard case let .success(app) = boot.result else { return }
            switch new {
            case .active:
                app.sync.start()
                app.reader?.resume()
                app.library.emptyOldTrash()
                Task { await app.collectInbox() }
            case .background, .inactive:
                app.reader?.persist()
                app.library.saveLocalNow()
                if new == .background { app.sync.pause() }
            @unknown default: break
            }
        }
    }
}

/// Démarrage : ouvre la bibliothèque, ou dit clairement pourquoi c'est impossible.
@MainActor
private final class Boot {
    let result: Result<AppModel, Error>

    init() {
        #if DEBUG
        if let test = TestLaunch.current { result = Result { try test.prepare() }; return }
        #endif
        result = Result { try AppModel(root: AppModel.defaultRoot) }
    }
}

private struct StartFailure: View {
    let message: String
    var body: some View {
        ContentUnavailableView {
            Label("Volti ne peut pas ouvrir ta bibliothèque", systemImage: "externaldrive.badge.exclamationmark")
        } description: {
            Text("\(message)\nVérifie qu'il reste de la place sur l'iPad, puis relance l'app. Tes partitions n'ont pas été touchées.")
        }
    }
}

/// La première fenêtre porte la bibliothèque ; les suivantes servent à garder une autre partition sous les yeux.
private struct MainWindow: View {
    @Environment(AppModel.self) private var app
    @State private var token = UUID()

    var body: some View {
        Group {
            if app.principal == nil || app.principal == token { RootView() } else { SecondWindow(score: nil) { app.principal = token } }
        }
        .onAppear { if app.principal == nil { app.principal = token } }
        .onDisappear { if app.principal == token { app.principal = nil } }
    }
}

/// Une partition dans sa propre fenêtre, à côté de la principale. Sans métronome ni son : ils restent dans la première.
struct SecondWindow: View {
    static let id = "partition"
    @Environment(AppModel.self) private var app
    let score: UUID?
    var takeOver: (() -> Void)?
    @State private var reader: ReaderModel?
    @State private var search = ""
    @State private var opened = false

    var body: some View {
        Group {
            if let reader {
                ReaderScreen(model: reader)
            } else {
                NavigationStack {
                    List(app.library.find(.all, text: search, sort: .title)) { s in
                        Button { open(s.id) } label: { ScoreRow(score: s, isSelected: nil).contentShape(Rectangle()) }.buttonStyle(.plain)
                    }
                    .searchable(text: $search, prompt: "Titre, compositeur…")
                    .navigationTitle("Autre partition")
                    .toolbar { if let takeOver { Button("Bibliothèque complète") { takeOver() } } }
                }
            }
        }
        .onAppear {
            guard !opened else { return }
            opened = true
            if let score { open(score) }
        }
        .onDisappear { reader?.persist() }
    }

    private func open(_ id: UUID) {
        guard app.library.scores[id] != nil else { return }
        let model = ReaderModel(app: app, items: [QueueItem(score: id)], isMain: false)
        model.onClose = { reader = nil }
        reader = model
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        LibraryScreen()
            .fullScreenCover(item: $app.reader) { model in
                ReaderScreen(model: model)
                    .overlay(alignment: .bottom) { toast(app) }
                    .environment(app)
                    .tint(.crayonBleu)
            }
            .overlay(alignment: .bottom) { if app.reader == nil { toast(app) } }
            .onOpenURL { app.open(url: $0) }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                if let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String { app.open(spotlight: id) }
            }
            .alert("Relier cet appareil ?", isPresented: Binding(get: { app.invitation != nil }, set: { if !$0 { app.invitation = nil } })) {
                Button("Annuler", role: .cancel) { app.invitation = nil }
                Button("Relier") {
                    guard let account = app.invitation else { return }
                    app.invitation = nil
                    do {
                        try app.sync.join(account)
                        app.say("Synchronisation activée", tone: .success)
                    } catch { app.say(error.localizedDescription, tone: .problem) }
                }
            } message: {
                Text("Les partitions de cet appareil rejoindront la bibliothèque sur \(app.invitation?.server.host() ?? "le serveur"), et l'inverse.")
            }
    }

    @ViewBuilder private func toast(_ app: AppModel) -> some View {
        if let toast = app.toast {
            ToastView(toast: toast)
                .id(toast.id)
                .padding(.bottom, 96)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(false)
        }
    }
}
