import PencilKit
import UIKit

/// Dessine l'encre et les symboles sur une image transparente, ou dans un PDF.
enum InkRenderer {
    struct Request: Hashable, Sendable {
        var contents: [LayerContent]
        var pageSize: CGSize
        var region: CropRect
        var pixelWidth: Int
        var paper: Paper
    }

    static func drawing(_ data: Data) -> PKDrawing? {
        data.isEmpty ? nil : try? PKDrawing(data: data)
    }

    static func image(_ r: Request) -> UIImage? {
        let visible = r.contents.filter { !$0.isEmpty }
        guard !visible.isEmpty else { return nil }
        let region = CGRect(x: r.region.x * r.pageSize.width, y: r.region.y * r.pageSize.height,
                            width: r.region.width * r.pageSize.width, height: r.region.height * r.pageSize.height)
        guard region.width > 0.5, region.height > 0.5 else { return nil }
        let scale = CGFloat(r.pixelWidth) / region.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        let pixels = CGSize(width: CGFloat(r.pixelWidth), height: (region.height * scale).rounded())
        return UIGraphicsImageRenderer(size: pixels, format: format).image { context in
            for content in visible {
                if let drawing = drawing(content.ink) {
                    inkImage(drawing, region: region, scale: scale, paper: r.paper)
                        .draw(in: CGRect(origin: .zero, size: pixels))
                }
                let c = context.cgContext
                c.saveGState()
                c.scaleBy(x: scale, y: scale)
                c.translateBy(x: -region.minX, y: -region.minY)
                StampArt.draw(content.stamps, in: c, paper: r.paper)
                c.restoreGState()
            }
        }
    }

    static func inkImage(_ drawing: PKDrawing, region: CGRect, scale: CGFloat, paper: Paper) -> UIImage {
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: paper.interfaceStyle).performAsCurrent {
            image = drawing.image(from: region, scale: scale)
        }
        return image
    }

    /// Fusion de deux versions d'une même page annotée sur deux appareils :
    /// on garde les traits de l'un et de l'autre, et on respecte ce que chacun a gommé.
    @Sendable static func merge(base: Data?, local: Data?, remote: Data?) -> Data? {
        guard let local else { return base == remote ? nil : remote }
        guard let remote else { return base == local ? nil : local }
        let decoder = JSONDecoder.volti
        guard var l = try? decoder.decode(LayerContent.self, from: local) else { return remote }
        guard let r = try? decoder.decode(LayerContent.self, from: remote) else { return local }
        let b = base.flatMap { try? decoder.decode(LayerContent.self, from: $0) } ?? LayerContent()

        let known = Set(b.stamps.map(\.id)), there = Set(r.stamps.map(\.id)), here = Set(l.stamps.map(\.id))
        l.stamps.removeAll { known.contains($0.id) && !there.contains($0.id) }
        l.stamps.append(contentsOf: r.stamps.filter { !here.contains($0.id) && !known.contains($0.id) })

        if l.ink != r.ink {
            let ld = drawing(l.ink) ?? PKDrawing(), rd = drawing(r.ink) ?? PKDrawing(), bd = drawing(b.ink) ?? PKDrawing()
            let bk = Set(bd.strokes.map(key)), rk = Set(rd.strokes.map(key)), lk = Set(ld.strokes.map(key))
            var strokes = ld.strokes.filter { !(bk.contains(key($0)) && !rk.contains(key($0))) }
            strokes += rd.strokes.filter { !lk.contains(key($0)) && !bk.contains(key($0)) }
            l.ink = strokes.isEmpty ? Data() : PKDrawing(strokes: strokes).dataRepresentation()
        }
        return l.isEmpty ? nil : try? JSONEncoder.volti.encode(l)
    }

    /// De quoi reconnaître un même trait dans deux copies d'un dessin.
    private static func key(_ stroke: PKStroke) -> String {
        let first = stroke.path.first?.location ?? .zero
        return String(format: "%.3f|%d|%.2f|%.2f", stroke.path.creationDate.timeIntervalSince1970, stroke.path.count, first.x, first.y)
    }
}
