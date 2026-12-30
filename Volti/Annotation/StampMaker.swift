import PencilKit
import SwiftUI

/// Dessiner son propre tampon : il se pose ensuite d'un toucher, dans la couleur choisie.
struct StampMaker: View {
    @Environment(\.dismiss) private var dismiss
    let done: (CustomStamp) -> Void
    @State private var drawing = PKDrawing()

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                StampCanvas(drawing: $drawing)
                    .aspectRatio(1, contentMode: .fit)
                    .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
                    .frame(maxWidth: 380)
                    .accessibilityIdentifier("feuille-tampon")
                Text("Dessine au stylet ou au doigt. La couleur se choisit au moment de poser.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Recommencer") { drawing = PKDrawing() }.disabled(drawing.strokes.isEmpty)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Nouveau tampon")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Garder", action: keep).disabled(drawing.strokes.isEmpty) }
            }
        }
        .interactiveDismissDisabled(!drawing.strokes.isEmpty)
    }

    private func keep() {
        let strokes = drawing.strokes.map { stroke in
            stroke.path.interpolatedPoints(by: .distance(3)).map { p -> TraceShape.Point in
                let q = p.location.applying(stroke.transform)
                return .init(x: q.x, y: q.y)
            }
        }
        if let shape = TraceShape(strokes: strokes, width: 7) { done(CustomStamp(key: shape.key, size: 44)) }
        dismiss()
    }
}

private struct StampCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing

    func makeUIView(context: Context) -> PKCanvasView {
        let v = PKCanvasView()
        v.drawingPolicy = .anyInput
        v.backgroundColor = .clear
        v.tool = PKInkingTool(.monoline, color: .label, width: 7)
        v.isScrollEnabled = false
        v.delegate = context.coordinator
        return v
    }

    func updateUIView(_ v: PKCanvasView, context: Context) {
        context.coordinator.owner = self
        if v.drawing != drawing { v.drawing = drawing }
    }

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var owner: StampCanvas
        init(owner: StampCanvas) { self.owner = owner }
        func canvasViewDrawingDidChange(_ v: PKCanvasView) {
            let new = v.drawing
            Task { @MainActor in owner.drawing = new }
        }
    }
}
