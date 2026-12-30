import CoreText
import UIKit

/// Le catalogue des symboles, dessinés avec Bravura, la police de gravure de Steinberg.
struct Symbol: Identifiable, Hashable {
    let id: String
    let name: String
    let kind: Stamp.Kind
    /// Corps par défaut, en points de page.
    var size: Double = 26

    static func glyph(_ code: UInt32, _ name: String, size: Double = 26) -> Symbol {
        let text = UnicodeScalar(code).map { String(Character($0)) } ?? "?"
        return Symbol(id: "g\(String(code, radix: 16))", name: name, kind: .glyph(text), size: size)
    }

    static func shape(_ key: String, _ name: String, size: Double = 40) -> Symbol {
        Symbol(id: "s\(key)", name: name, kind: .shape(key), size: size)
    }

    static func text(_ text: String, _ name: String? = nil, size: Double = 16) -> Symbol {
        Symbol(id: "t\(text)", name: name ?? text, kind: .text(text), size: size)
    }
}

struct SymbolFamily: Identifiable, Hashable {
    let name: String
    let icon: String
    let symbols: [Symbol]
    var id: String { name }

    static let all: [SymbolFamily] = [
        SymbolFamily(name: "Doigtés", icon: "hand.raised", symbols:
            (0...5).map { .text("\($0)", "Doigt \($0)", size: 15) }
            + ["p", "i", "m", "a"].map { .text($0, "Main droite : \($0)", size: 15) }
            + ["I", "II", "III", "IV", "V"].map { .text($0, "Position \($0)", size: 13) }),
        SymbolFamily(name: "Nuances", icon: "speaker.wave.2", symbols: [
            .glyph(0xE52B, "pianissimo"), .glyph(0xE520, "piano"), .glyph(0xE52C, "mezzo piano"),
            .glyph(0xE52D, "mezzo forte"), .glyph(0xE522, "forte"), .glyph(0xE52F, "fortissimo"),
            .glyph(0xE539, "sforzando"), .glyph(0xE534, "fortepiano"),
            .shape("crescendo", "crescendo", size: 60), .shape("decrescendo", "decrescendo", size: 60)]),
        SymbolFamily(name: "Phrasé", icon: "wind", symbols: [
            .glyph(0xE612, "Poussé"), .glyph(0xE610, "Tiré"), .glyph(0xE4CE, "Respiration"),
            .glyph(0xE4D1, "Césure", size: 30), .glyph(0xE4C0, "Point d'orgue"), .glyph(0xE4A0, "Accent"),
            .glyph(0xE4A2, "Staccato"), .glyph(0xE4A4, "Tenuto"), .glyph(0xE4AC, "Marcato"),
            .shape("slur", "Liaison", size: 60), .glyph(0xE650, "Pédale"), .glyph(0xE655, "Lever la pédale")]),
        SymbolFamily(name: "Notes", icon: "music.note", symbols: [
            .glyph(0xE262, "Dièse"), .glyph(0xE260, "Bémol"), .glyph(0xE261, "Bécarre"),
            .glyph(0xE263, "Double dièse"), .glyph(0xE264, "Double bémol"), .glyph(0xE566, "Trille"),
            .glyph(0xE56C, "Mordant supérieur"), .glyph(0xE56D, "Mordant inférieur"), .glyph(0xE567, "Gruppetto"), .glyph(0xE1D5, "Noire"), .glyph(0xE1D7, "Croche"),
            .glyph(0xE1D3, "Blanche")]),
        SymbolFamily(name: "Repères", icon: "eye", symbols: [
            .shape("glasses", "Attention"), .shape("circle", "Entourer", size: 46), .shape("box", "Encadrer", size: 46),
            .shape("arrow", "Flèche", size: 46), .shape("star", "Étoile", size: 24), .shape("check", "Fait", size: 24),
            .glyph(0xE047, "Segno", size: 30), .glyph(0xE048, "Coda", size: 30),
            .text("V.S.", "Tourner vite", size: 18), .text("!", "Important", size: 26), .text("?", "À revoir", size: 26)]),
    ]
}

/// Transforme un symbole en tracé vectoriel : net à tous les zooms, à l'écran comme dans le PDF exporté.
enum StampArt {
    private static let musicFont: CTFont = {
        if let url = Bundle.main.url(forResource: "Bravura", withExtension: "otf"),
           let descriptor = (CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first {
            return CTFontCreateWithFontDescriptor(descriptor, 100, nil)
        }
        return CTFontCreateWithName("Helvetica" as CFString, 100, nil)
    }()

    private static let textFont: CTFont = {
        let base = UIFont.systemFont(ofSize: 100, weight: .semibold)
        let rounded = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 100) } ?? base
        return rounded as CTFont
    }()

    struct Art { var path: CGPath; var strokeWidth: CGFloat? }

    private static let cache = NSCache<NSString, CGPathBox>()
    private final class CGPathBox { let art: Art; init(_ a: Art) { art = a } }

    /// Tracé centré sur (0, 0), axe y vers le bas, à la taille demandée, sans rotation.
    static func art(_ kind: Stamp.Kind, size: Double) -> Art {
        let key = "\(kind)|\(size)" as NSString
        if let hit = cache.object(forKey: key) { return hit.art }
        let art: Art
        switch kind {
        case let .glyph(g): art = Art(path: centered(outline(g, font: musicFont, size: size)), strokeWidth: nil)
        case let .text(t): art = Art(path: centered(outline(t, font: textFont, size: size)), strokeWidth: nil)
        case let .shape(s): art = shape(s, size: size)
        }
        cache.setObject(CGPathBox(art), forKey: key)
        return art
    }

    /// Transformation page → symbole posé (position et rotation).
    static func placement(_ s: Stamp) -> CGAffineTransform {
        CGAffineTransform(translationX: s.x, y: s.y).rotated(by: s.rotation)
    }

    /// Cadre du symbole avant rotation, centré sur (0, 0).
    static func bounds(_ s: Stamp) -> CGRect {
        let a = art(s.kind, size: s.size)
        let box = a.path.boundingBoxOfPath
        guard !box.isNull, box.width.isFinite else { return CGRect(x: -8, y: -8, width: 16, height: 16) }
        let grow = (a.strokeWidth ?? 0) / 2
        return box.insetBy(dx: -grow, dy: -grow)
    }

    static func draw(_ stamps: [Stamp], in c: CGContext, paper: Paper) {
        for s in stamps {
            let a = art(s.kind, size: s.size)
            c.saveGState()
            c.concatenate(placement(s))
            c.addPath(a.path)
            let color = color(s, on: paper).cgColor
            if let w = a.strokeWidth {
                c.setStrokeColor(color)
                c.setLineWidth(w)
                c.setLineCap(.round)
                c.setLineJoin(.round)
                c.strokePath()
            } else {
                c.setFillColor(color)
                c.fillPath()
            }
            c.restoreGState()
        }
    }

    /// Sur papier de nuit, une encre sombre doit s'éclaircir, comme celle du stylet.
    static func color(_ s: Stamp, on paper: Paper) -> UIColor {
        let color = UIColor(hexString: s.color)
        guard paper == .night else { return color }
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        return UIColor(hue: h, saturation: sat * 0.65, brightness: max(b, 0.95), alpha: a)
    }

    private static func outline(_ text: String, font: CTFont, size: Double) -> CGPath {
        let sized = CTFontCreateCopyWithAttributes(font, size, nil, nil)
        let string = NSAttributedString(string: text, attributes: [.font: sized])
        let line = CTLineCreateWithAttributedString(string)
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let runFont = (attributes[kCTFontAttributeName as String]).map { $0 as! CTFont } ?? sized
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for i in 0..<count {
                guard let g = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) else { continue }
                path.addPath(g, transform: CGAffineTransform(translationX: positions[i].x, y: positions[i].y))
            }
        }
        return path
    }

    /// Les polices ont l'axe y vers le haut : on retourne et on centre.
    private static func centered(_ path: CGPath) -> CGPath {
        let box = path.boundingBoxOfPath
        guard !box.isNull else { return path }
        var t = CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: -box.midX, y: -box.midY)
        return path.copy(using: &t) ?? path
    }

    private static func shape(_ name: String, size s: Double) -> Art {
        let p = CGMutablePath()
        let line = max(1.4, s * 0.035)
        if let trace = TraceShape(key: name) {
            for stroke in trace.strokes {
                let q = stroke.map { CGPoint(x: $0.x * s, y: $0.y * s) }
                p.move(to: q[0])
                if q.count == 1 { p.addLine(to: q[0]) }
                // On passe par les milieux : la courbe reste souple, sans angle.
                for i in q.indices.dropFirst() {
                    let middle = CGPoint(x: (q[i - 1].x + q[i].x) / 2, y: (q[i - 1].y + q[i].y) / 2)
                    p.addQuadCurve(to: i == q.count - 1 ? q[i] : middle, control: q[i - 1])
                }
            }
            return Art(path: p, strokeWidth: CGFloat(trace.width * s))
        }
        switch name {
        case "crescendo":
            p.move(to: CGPoint(x: s / 2, y: -s * 0.1)); p.addLine(to: CGPoint(x: -s / 2, y: 0)); p.addLine(to: CGPoint(x: s / 2, y: s * 0.1))
        case "decrescendo":
            p.move(to: CGPoint(x: -s / 2, y: -s * 0.1)); p.addLine(to: CGPoint(x: s / 2, y: 0)); p.addLine(to: CGPoint(x: -s / 2, y: s * 0.1))
        case "slur":
            p.move(to: CGPoint(x: -s / 2, y: s * 0.1))
            p.addCurve(to: CGPoint(x: s / 2, y: s * 0.1), control1: CGPoint(x: -s * 0.25, y: -s * 0.18), control2: CGPoint(x: s * 0.25, y: -s * 0.18))
        case "circle":
            p.addEllipse(in: CGRect(x: -s / 2, y: -s * 0.36, width: s, height: s * 0.72))
        case "box":
            p.addRoundedRect(in: CGRect(x: -s / 2, y: -s * 0.36, width: s, height: s * 0.72), cornerWidth: s * 0.06, cornerHeight: s * 0.06)
        case "arrow":
            p.move(to: CGPoint(x: -s / 2, y: 0)); p.addLine(to: CGPoint(x: s / 2, y: 0))
            p.move(to: CGPoint(x: s * 0.28, y: -s * 0.18)); p.addLine(to: CGPoint(x: s / 2, y: 0)); p.addLine(to: CGPoint(x: s * 0.28, y: s * 0.18))
        case "check":
            p.move(to: CGPoint(x: -s * 0.4, y: 0)); p.addLine(to: CGPoint(x: -s * 0.1, y: s * 0.32)); p.addLine(to: CGPoint(x: s * 0.42, y: -s * 0.36))
            return Art(path: p, strokeWidth: CGFloat(max(2, s * 0.12)))
        case "star":
            for i in 0..<10 {
                let r = i % 2 == 0 ? s / 2 : s * 0.21
                let a = -Double.pi / 2 + Double(i) * .pi / 5
                let q = CGPoint(x: r * cos(a), y: r * sin(a))
                i == 0 ? p.move(to: q) : p.addLine(to: q)
            }
            p.closeSubpath()
            return Art(path: p, strokeWidth: nil)
        case "glasses":
            let r = s * 0.17
            p.addEllipse(in: CGRect(x: -s * 0.4, y: -r, width: r * 2, height: r * 2))
            p.addEllipse(in: CGRect(x: s * 0.4 - r * 2, y: -r, width: r * 2, height: r * 2))
            p.move(to: CGPoint(x: -s * 0.4 + r * 2, y: -r * 0.25))
            p.addQuadCurve(to: CGPoint(x: s * 0.4 - r * 2, y: -r * 0.25), control: CGPoint(x: 0, y: -r * 0.8))
            p.move(to: CGPoint(x: -s * 0.4, y: -r * 0.2)); p.addLine(to: CGPoint(x: -s / 2, y: -r * 1.1))
            p.move(to: CGPoint(x: s * 0.4, y: -r * 0.2)); p.addLine(to: CGPoint(x: s / 2, y: -r * 1.1))
        default:
            p.addEllipse(in: CGRect(x: -s / 4, y: -s / 4, width: s / 2, height: s / 2))
        }
        return Art(path: p, strokeWidth: CGFloat(line))
    }
}
