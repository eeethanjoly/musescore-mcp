import SwiftUI
import UIKit

/// Pose la scène de lecture (UIKit) dans l'interface (SwiftUI).
struct StageHost: UIViewControllerRepresentable {
    let model: ReaderModel
    let images: PageImages
    let desk: InkDesk
    /// Lu par SwiftUI pour savoir quand rappeler `updateUIViewController`.
    let state: StageState?

    func makeUIViewController(context: Context) -> UIViewController {
        let controller: UIViewController & Stage
        if state?.flow.mode == .scroll {
            let s = ScrollStage(images: images, desk: desk)
            s.delegate = model
            controller = s
        } else {
            let s = PagedStage(images: images, desk: desk)
            s.delegate = model
            controller = s
        }
        model.attach(controller)
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        if let state, let stage = controller as? any Stage { stage.apply(state, direction: 0) }
        // Après un panneau ou un champ de texte, la pédale doit retrouver le lecteur.
        if model.panel == nil, model.mode == .reading, controller.view.window != nil, !controller.isFirstResponder {
            DispatchQueue.main.async { controller.becomeFirstResponder() }
        }
    }
}

struct AnnotationHost: UIViewControllerRepresentable {
    let reader: ReaderModel
    let model: AnnotationModel
    let page: PageRef
    let images: PageImages
    let desk: InkDesk
    // Observés pour déclencher la mise à jour.
    let tool: AnnotationTool
    let layer: UUID
    let finger: Bool

    func makeUIViewController(context: Context) -> AnnotationStage {
        AnnotationStage(reader: reader, model: model, page: page, images: images, desk: desk)
    }

    func updateUIViewController(_ controller: AnnotationStage, context: Context) {
        controller.show(page)
        controller.refresh()
    }
}

/// Écoute la pédale quand aucune page n'est affichée (pause d'une setlist, téléchargement).
struct KeyListener: UIViewControllerRepresentable {
    let onKey: (Int) -> Bool

    func makeUIViewController(context: Context) -> Controller { Controller(onKey: onKey) }
    func updateUIViewController(_ c: Controller, context: Context) { c.onKey = onKey }

    final class Controller: UIViewController {
        var onKey: (Int) -> Bool

        init(onKey: @escaping (Int) -> Bool) {
            self.onKey = onKey
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var canBecomeFirstResponder: Bool { true }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); becomeFirstResponder() }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let handled = presses.contains { $0.key.map { onKey($0.keyCode.rawValue) } ?? false }
            if !handled { super.pressesBegan(presses, with: event) }
        }
    }
}
