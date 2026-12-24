import SwiftUI
import WebKit

/// Les grandes bibliothèques de partitions libres de droits : un PDF touché arrive directement dans Volti.
struct CatalogSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var site: Site?

    struct Site: Identifiable, Hashable {
        var name: String
        var detail: String
        var url: URL
        var id: URL { url }
    }

    static let sites: [Site] = [
        ("IMSLP", "Le plus grand fonds de partitions classiques numérisées", "https://imslp.org/wiki/Main_Page"),
        ("Mutopia", "Partitions classiques regravées, très nettes", "https://www.mutopiaproject.org"),
        ("Bibliothèque chorale CPDL", "Musique pour chœur", "https://www.cpdl.org"),
        ("Gallica", "Partitions de la Bibliothèque nationale de France", "https://gallica.bnf.fr"),
    ].compactMap { name, detail, address in URL(string: address).map { Site(name: name, detail: detail, url: $0) } }

    var body: some View {
        NavigationStack {
            List(Self.sites) { site in
                NavigationLink(value: site) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(site.name).font(.engraved(.headline))
                        Text(site.detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Partitions libres")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Site.self) { site in
                Browser(start: site.url) { result in
                    switch result {
                    case let .success(file): Task { await app.add([file]) }
                    case .failure: app.say("Le téléchargement a échoué.", tone: .problem)
                    }
                }
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(site.name)
                .navigationBarTitleDisplayMode(.inline)
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Terminé") { dismiss() } } }
            .overlay(alignment: .bottom) { if let toast = app.toast { ToastView(toast: toast).padding(.bottom, 30) } }
        }
    }

    private struct Browser: UIViewRepresentable {
        let start: URL
        let done: (Result<URL, Error>) -> Void

        func makeCoordinator() -> Coordinator { Coordinator(done: done) }

        func makeUIView(context: Context) -> WKWebView {
            let v = WKWebView()
            v.allowsBackForwardNavigationGestures = true
            v.navigationDelegate = context.coordinator
            v.load(URLRequest(url: start))
            return v
        }

        func updateUIView(_ v: WKWebView, context: Context) {}

        final class Coordinator: NSObject, WKNavigationDelegate, WKDownloadDelegate {
            let done: (Result<URL, Error>) -> Void
            private var targets: [ObjectIdentifier: URL] = [:]
            init(done: @escaping (Result<URL, Error>) -> Void) { self.done = done }

            func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
                response.response.mimeType == "application/pdf" || !response.canShowMIMEType ? .download : .allow
            }

            func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }
            func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }

            func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appendingPathComponent((suggestedFilename as NSString).lastPathComponent)
                targets[ObjectIdentifier(download)] = url
                return url
            }

            func downloadDidFinish(_ download: WKDownload) {
                if let url = targets.removeValue(forKey: ObjectIdentifier(download)) { done(.success(url)) }
            }

            func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
                targets[ObjectIdentifier(download)] = nil
                done(.failure(error))
            }
        }
    }
}
