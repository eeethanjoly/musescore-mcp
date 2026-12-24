import SwiftUI
import VisionKit

/// Le scanner de documents d'Apple : cadrage automatique, perspective redressée, une page après l'autre.
struct DocumentScanner: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    static var isSupported: Bool { VNDocumentCameraViewController.isSupported }

    var body: some View {
        Camera { images in
            dismiss()
            guard let images, !images.isEmpty else { return }
            Task {
                let title = "Scan du " + Date().formatted(.dateTime.day().month().hour().minute())
                do {
                    if try await Importer(library: app.library).add(images: images, title: title) != nil {
                        app.say(plural(images.count, "page scannée", "pages scannées"), tone: .success)
                    }
                } catch { app.say(error.localizedDescription, tone: .problem) }
            }
        }
        .ignoresSafeArea()
    }

    private struct Camera: UIViewControllerRepresentable {
        let done: ([UIImage]?) -> Void

        func makeCoordinator() -> Coordinator { Coordinator(done: done) }

        func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
            let c = VNDocumentCameraViewController()
            c.delegate = context.coordinator
            return c
        }

        func updateUIViewController(_ c: VNDocumentCameraViewController, context: Context) {}

        final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
            let done: ([UIImage]?) -> Void
            init(done: @escaping ([UIImage]?) -> Void) { self.done = done }

            func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
                done((0..<scan.pageCount).map { scan.imageOfPage(at: $0) })
            }

            func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { done(nil) }

            func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { done(nil) }
        }
    }
}
