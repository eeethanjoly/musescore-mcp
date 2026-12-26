import Foundation

/// Façon d'afficher les pages.
enum LayoutMode: String, Codable, CaseIterable, Sendable {
    case single, half, double, scroll, ribbon

    /// Les pages se suivent sans tourne.
    var isRolling: Bool { self == .scroll || self == .ribbon }
}

/// Où l'on se trouve dans la partition. `half` n'a de sens qu'en mode demi-page :
/// le haut de l'écran montre déjà la page suivante.
struct ReadingPosition: Hashable, Codable, Sendable {
    var page: Int
    var half: Bool = false

    init(page: Int, half: Bool = false) {
        self.page = page
        self.half = half
    }
}

/// Toute la logique « quelle page vient après », sans une ligne d'interface.
struct PageFlow: Equatable, Sendable {
    var count: Int
    var mode: LayoutMode
    /// En double page, la première page reste seule (comme la couverture d'un livre).
    var coverAlone: Bool = false

    /// Ramène une position dans les bornes, sur un début de double page si besoin.
    func normalized(_ p: ReadingPosition) -> ReadingPosition {
        guard count > 0 else { return ReadingPosition(page: 0) }
        let page = min(max(p.page, 0), count - 1)
        switch mode {
        case .single, .scroll, .ribbon:
            return ReadingPosition(page: page)
        case .half:
            return ReadingPosition(page: page, half: p.half && page + 1 < count)
        case .double:
            return ReadingPosition(page: spreadStart(of: page))
        }
    }

    func visiblePages(at p: ReadingPosition) -> [Int] {
        let p = normalized(p)
        guard count > 0 else { return [] }
        switch mode {
        case .single, .scroll, .ribbon:
            return [p.page]
        case .half:
            return p.half ? [p.page, p.page + 1] : [p.page]
        case .double:
            if coverAlone && p.page == 0 { return [0] }
            return p.page + 1 < count ? [p.page, p.page + 1] : [p.page]
        }
    }

    func next(after p: ReadingPosition) -> ReadingPosition? {
        let p = normalized(p)
        guard count > 0 else { return nil }
        switch mode {
        case .single, .scroll, .ribbon:
            return p.page + 1 < count ? ReadingPosition(page: p.page + 1) : nil
        case .half:
            guard p.page + 1 < count else { return nil }
            return p.half ? ReadingPosition(page: p.page + 1) : ReadingPosition(page: p.page, half: true)
        case .double:
            let step = visiblePages(at: p).count
            return p.page + step < count ? ReadingPosition(page: p.page + step) : nil
        }
    }

    func previous(before p: ReadingPosition) -> ReadingPosition? {
        let p = normalized(p)
        guard count > 0 else { return nil }
        switch mode {
        case .single, .scroll, .ribbon:
            return p.page > 0 ? ReadingPosition(page: p.page - 1) : nil
        case .half:
            // En arrière, on revient directement à une page entière : c'est ce qu'on veut pour une reprise.
            if p.half { return ReadingPosition(page: p.page) }
            return p.page > 0 ? ReadingPosition(page: p.page - 1) : nil
        case .double:
            return p.page > 0 ? ReadingPosition(page: spreadStart(of: p.page - 1)) : nil
        }
    }

    func isLast(_ p: ReadingPosition) -> Bool { next(after: p) == nil }

    private func spreadStart(of page: Int) -> Int {
        if coverAlone {
            return page == 0 ? 0 : (page % 2 == 1 ? page : page - 1)
        }
        return page - page % 2
    }
}

/// Place une page (éventuellement rognée) dans une zone d'écran.
struct PageGeometry: Equatable, Sendable {
    struct Size: Equatable, Sendable { var width: Double; var height: Double }
    struct Point: Equatable, Sendable { var x: Double; var y: Double }

    /// Taille de la page entière, rotation comprise, en points.
    var page: Size
    var crop: CropRect
    /// Zone disponible à l'écran.
    var area: Size
    /// Écran-par-point de page.
    let scale: Double
    /// Taille à l'écran de la partie visible.
    let visible: Size

    init(page: Size, crop: CropRect?, area: Size) {
        let crop = (crop ?? .full).clamped
        self.page = page
        self.crop = crop
        self.area = area
        let w = max(page.width * crop.width, 1)
        let h = max(page.height * crop.height, 1)
        let s = max(min(area.width / w, area.height / h), 0.0001)
        scale = s
        visible = Size(width: w * s, height: h * s)
    }

    /// Coin de la page entière, relatif au coin de la partie visible.
    var pageOrigin: Point {
        Point(x: -crop.x * page.width * scale, y: -crop.y * page.height * scale)
    }

    var fullSize: Size { Size(width: page.width * scale, height: page.height * scale) }

    /// Point de la partie visible → point de page (en points de page).
    func pagePoint(fromVisible p: Point) -> Point {
        Point(x: (p.x - pageOrigin.x) / scale, y: (p.y - pageOrigin.y) / scale)
    }

    func visiblePoint(fromPage p: Point) -> Point {
        Point(x: p.x * scale + pageOrigin.x, y: p.y * scale + pageOrigin.y)
    }
}

/// Rognage automatique : le cadre de l'encre dans une image en niveaux de gris.
enum InkBounds {
    /// - Parameters:
    ///   - pixels: luminance, une ligne après l'autre (0 = noir).
    ///   - threshold: en dessous, on considère que c'est de l'encre.
    /// - Returns: un cadre normalisé avec une petite marge, ou `nil` si la page est vide ou déjà pleine.
    static func detect(pixels: [UInt8], width: Int, height: Int, threshold: UInt8 = 150, margin: Double = 0.012) -> CropRect? {
        guard width > 8, height > 8, pixels.count >= width * height else { return nil }
        var columns = [Int](repeating: 0, count: width)
        var rows = [Int](repeating: 0, count: height)
        for y in 0..<height {
            let line = y * width
            for x in 0..<width where pixels[line + x] < threshold {
                columns[x] += 1
                rows[y] += 1
            }
        }
        // Deux pixels isolés (poussière d'un scan) ne comptent pas.
        let minInRow = max(2, width / 300)
        let minInColumn = max(2, height / 300)
        guard let top = rows.firstIndex(where: { $0 >= minInRow }),
              let bottom = rows.lastIndex(where: { $0 >= minInRow }),
              let left = columns.firstIndex(where: { $0 >= minInColumn }),
              let right = columns.lastIndex(where: { $0 >= minInColumn }),
              bottom > top, right > left else { return nil }
        let x0 = max(Double(left) / Double(width) - margin, 0)
        let y0 = max(Double(top) / Double(height) - margin, 0)
        let x1 = min(Double(right + 1) / Double(width) + margin, 1)
        let y1 = min(Double(bottom + 1) / Double(height) + margin, 1)
        let rect = CropRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        // Une page presque vide (un titre seul) ne doit pas être agrandie dix fois.
        guard rect.width > 0.35, rect.height > 0.2 else { return nil }
        if rect.width > 0.97 && rect.height > 0.97 { return nil }
        return rect
    }

    /// Un seul cadre pour toute la partition, pour que la taille ne change pas à chaque tourne.
    static func union(_ rects: [CropRect]) -> CropRect? {
        guard var r = rects.first else { return nil }
        for o in rects.dropFirst() {
            let x0 = min(r.x, o.x), y0 = min(r.y, o.y)
            let x1 = max(r.x + r.width, o.x + o.width), y1 = max(r.y + r.height, o.y + o.height)
            r = CropRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        return r
    }
}
