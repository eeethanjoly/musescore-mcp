import CoreGraphics
import UIKit

/// Un PDF ouvert pour la lecture. Tout le dessin se fait ici, hors du fil principal :
/// une instance = un document = un seul dessin à la fois.
actor ScoreDocument {
    /// Ce qu'il faut dessiner. Deux demandes égales donnent la même image.
    struct Request: Hashable, Sendable {
        var source: Int?
        var rotation: Int
        /// Partie de la page à dessiner (normalisée).
        var region: CropRect
        var pixelWidth: Int
        var paper: Paper
    }

    nonisolated let url: URL
    nonisolated let pageCount: Int
    nonisolated let clean: Int
    /// Taille de chaque page du PDF, sa propre rotation comprise.
    nonisolated private let sizes: [CGSize]
    private let document: CGPDFDocument

    /// - Parameter clean: nettoyage du scan, de 0 (aucun) à 3 (fort).
    init?(url: URL, clean: Int = 0) {
        guard let document = CGPDFDocument(url as CFURL), !document.isEncrypted || document.isUnlocked,
              document.numberOfPages > 0 else { return nil }
        self.url = url
        self.clean = clean
        self.document = document
        pageCount = document.numberOfPages
        sizes = (1...document.numberOfPages).map { n in
            guard let page = document.page(at: n) else { return Self.a4 }
            return Self.naturalSize(of: page)
        }
    }

    static let a4 = CGSize(width: 595.28, height: 841.89)

    private static func naturalSize(of page: CGPDFPage) -> CGSize {
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        guard box.width > 1, box.height > 1, box.width.isFinite, box.height.isFinite else { return a4 }
        let turned = ((page.rotationAngle % 180) + 180) % 180 == 90
        return turned ? CGSize(width: box.height, height: box.width) : box.size
    }

    /// Taille d'une page telle qu'on l'affiche, en points.
    nonisolated func size(of page: PageRef) -> CGSize {
        let base = page.source.flatMap { sizes.indices.contains($0) ? sizes[$0] : nil } ?? sizes.first ?? Self.a4
        return page.rotation % 180 == 0 ? base : CGSize(width: base.height, height: base.width)
    }

    func render(_ r: Request) -> UIImage? {
        let ref = PageRef(source: r.source, rotation: r.rotation)
        let full = size(of: ref)
        let region = CGRect(x: r.region.x * full.width, y: r.region.y * full.height,
                            width: r.region.width * full.width, height: r.region.height * full.height)
        guard region.width > 0.5, region.height > 0.5, r.pixelWidth > 0 else { return nil }
        let scale = CGFloat(r.pixelWidth) / region.width
        let pixels = CGSize(width: CGFloat(r.pixelWidth), height: (region.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: pixels, format: format).image { context in
            let c = context.cgContext
            c.setFillColor(UIColor.white.cgColor)
            c.fill(CGRect(origin: .zero, size: pixels))
            c.saveGState()
            c.scaleBy(x: scale, y: scale)
            c.translateBy(x: -region.minX, y: -region.minY)
            draw(source: r.source, rotation: r.rotation, size: full, in: c)
            c.restoreGState()
            Self.tint(c, rect: CGRect(origin: .zero, size: pixels), paper: r.paper)
        }
    }

    /// Dessine une page entière, origine en haut à gauche, dans un contexte en points.
    func draw(source: Int?, rotation: Int, size: CGSize, in c: CGContext) {
        guard let source, let page = document.page(at: source + 1) else { return }
        c.saveGState()
        c.translateBy(x: 0, y: size.height)
        c.scaleBy(x: 1, y: -1)
        c.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                               rotate: Int32(rotation), preserveAspectRatio: true))
        c.clip(to: page.getBoxRect(.cropBox))
        c.interpolationQuality = .high
        c.drawPDFPage(page)
        c.restoreGState()
        bleach(c, CGRect(origin: .zero, size: size))
    }

    /// Le gris du papier devient blanc, puis le gris de l'encre devient noir.
    private func bleach(_ c: CGContext, _ rect: CGRect) {
        guard clean > 0 else { return }
        let (white, black): (CGFloat, CGFloat) = [(0.12, 0.82), (0.24, 0.66), (0.36, 0.5)][min(clean, 3) - 1]
        c.saveGState()
        c.setBlendMode(.colorDodge)
        c.setFillColor(gray: white, alpha: 1)
        c.fill(rect)
        c.setBlendMode(.colorBurn)
        c.setFillColor(gray: black, alpha: 1)
        c.fill(rect)
        c.restoreGState()
    }

    /// Crème : le papier est teinté. Nuit : noir et blanc s'échangent, sans noir absolu ni blanc brutal.
    private static func tint(_ c: CGContext, rect: CGRect, paper: Paper) {
        switch paper {
        case .white: break
        case .cream:
            c.setBlendMode(.multiply)
            c.setFillColor(Paper.cream.color.cgColor)
            c.fill(rect)
        case .night:
            c.setBlendMode(.difference)
            c.setFillColor(UIColor.white.cgColor)
            c.fill(rect)
            c.setBlendMode(.multiply)
            c.setFillColor(Paper.night.inkColor.cgColor)
            c.fill(rect)
            c.setBlendMode(.screen)
            c.setFillColor(Paper.night.color.cgColor)
            c.fill(rect)
        }
        c.setBlendMode(.normal)
    }

    /// Cadre utile d'une page, pour le rognage automatique.
    func inkBounds(of page: PageRef) -> CropRect? {
        grayscale(page, width: 320).flatMap { InkBounds.detect(pixels: $0.pixels, width: 320, height: $0.height) }
    }

    /// Les systèmes d'une page, de haut en bas.
    /// Le calcul se fait hors de ce document : il ne doit jamais faire attendre le dessin d'une page.
    nonisolated func systems(of page: PageRef) async -> [SystemBand] {
        guard let image = await grayscale(page, width: SystemFinder.width) else { return [] }
        return await Task.detached(priority: .utility) {
            SystemFinder.detect(pixels: image.pixels, width: SystemFinder.width, height: image.height)
        }.value
    }

    private func grayscale(_ page: PageRef, width: Int) -> (pixels: [UInt8], height: Int)? {
        guard page.source != nil else { return nil }
        let full = size(of: page)
        let height = max(1, Int((CGFloat(width) * full.height / full.width).rounded()))
        guard height < width * 12 else { return nil }
        var pixels = [UInt8](repeating: 255, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let c = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.setFillColor(gray: 1, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // Un contexte brut a son origine en bas : on le retourne pour dessiner comme à l'écran.
            c.translateBy(x: 0, y: CGFloat(height))
            c.scaleBy(x: CGFloat(width) / full.width, y: -CGFloat(height) / full.height)
            draw(source: page.source, rotation: page.rotation, size: full, in: c)
            return true
        }
        return drawn ? (pixels, height) : nil
    }

    /// Même cadre pour toutes les pages : la musique garde sa taille d'une page à l'autre.
    func commonInkBounds(of pages: [PageRef]) -> CropRect? {
        var rects: [CropRect] = []
        // Trente pages suffisent pour connaître les marges d'un recueil.
        let step = max(1, pages.count / 30)
        for index in stride(from: 0, to: pages.count, by: step) {
            if Task.isCancelled { return nil }
            if let r = inkBounds(of: pages[index]) { rects.append(r) }
        }
        return InkBounds.union(rects)
    }

    /// Titre inscrit dans le PDF, s'il a l'air d'un vrai titre.
    var embeddedTitle: String? { info("Title") }
    var embeddedAuthor: String? { info("Author") }

    private func info(_ key: String) -> String? {
        guard let dictionary = document.info else { return nil }
        var raw: CGPDFStringRef?
        guard CGPDFDictionaryGetString(dictionary, key, &raw), let raw,
              let text = CGPDFStringCopyTextString(raw) as String? else { return nil }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count >= 2 && clean.count < 120 ? clean : nil
    }
}
