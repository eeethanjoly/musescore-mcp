import PencilKit
import UIKit

/// Le contenu des calques de la partition ouverte : lu une fois, gardé en mémoire, écrit au fil des traits.
@MainActor
final class InkDesk {
    let score: UUID
    private unowned let library: Library
    private var contents: [Key: LayerContent] = [:]
    /// Augmente à chaque changement : les vues savent qu'elles doivent se redessiner.
    private(set) var revision = 0

    private struct Key: Hashable { var page: UUID; var layer: UUID }

    init(score: UUID, library: Library) {
        self.score = score
        self.library = library
    }

    func content(page: UUID, layer: UUID) -> LayerContent {
        let key = Key(page: page, layer: layer)
        if let known = contents[key] { return known }
        let loaded = library.layerContent(score: score, page: page, layer: layer)
        contents[key] = loaded
        return loaded
    }

    func save(_ content: LayerContent, page: UUID, layer: UUID) {
        let key = Key(page: page, layer: layer)
        guard contents[key] != content else { return }
        contents[key] = content
        revision += 1
        library.save(content, score: score, page: page, layer: layer)
    }

    func saveInk(_ drawing: PKDrawing, page: UUID, layer: UUID) {
        saveInk(drawing.strokes.isEmpty ? Data() : drawing.dataRepresentation(), page: page, layer: layer)
    }

    func saveInk(_ ink: Data, page: UUID, layer: UUID) {
        var content = content(page: page, layer: layer)
        content.ink = ink
        save(content, page: page, layer: layer)
    }

    /// La synchronisation a changé des pages : on relira le disque.
    func forget() {
        contents.removeAll()
        revision += 1
    }
}

/// Passe de l'outil enregistré à l'outil PencilKit, et retour.
enum PencilTools {
    static func tool(_ saved: SavedTool) -> PKTool {
        switch saved.kind {
        case .eraser: return PKEraserTool(.vector)
        case .lasso: return PKLassoTool()
        default:
            return PKInkingTool(inkType(saved.kind), color: UIColor(hexString: saved.color), width: CGFloat(saved.width))
        }
    }

    static func saved(_ tool: PKTool, previous: SavedTool) -> SavedTool {
        switch tool {
        case let ink as PKInkingTool:
            return SavedTool(kind: kind(ink.inkType), color: hex(ink.color), width: Double(ink.width))
        case is PKEraserTool: return SavedTool(kind: .eraser, color: previous.color, width: previous.width)
        case is PKLassoTool: return SavedTool(kind: .lasso, color: previous.color, width: previous.width)
        default: return previous
        }
    }

    private static func inkType(_ kind: SavedTool.Kind) -> PKInkingTool.InkType {
        switch kind {
        case .pencil: .pencil
        case .marker: .marker
        case .fountain: .fountainPen
        case .monoline: .monoline
        case .crayon: .crayon
        case .watercolor: .watercolor
        default: .pen
        }
    }

    private static func kind(_ type: PKInkingTool.InkType) -> SavedTool.Kind {
        switch type {
        case .pencil: .pencil
        case .marker: .marker
        case .fountainPen: .fountain
        case .monoline: .monoline
        case .crayon: .crayon
        case .watercolor: .watercolor
        default: .pen
        }
    }

    static func hex(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}
