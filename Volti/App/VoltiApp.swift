import SwiftUI

@main
struct VoltiApp: App {
    @State private var boot = Boot()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                switch boot.result {
                case let .success(app): RootView().environment(app)
                case let .failure(error): StartFailure(message: error.localizedDescription)
                }
            }
            .tint(.crayonBleu)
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
