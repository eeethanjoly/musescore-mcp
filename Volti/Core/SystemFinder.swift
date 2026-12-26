import Foundation

/// Une ligne de musique dans la page : du premier au dernier trait de portée, et l'espace libre autour.
struct SystemBand: Codable, Hashable, Sendable {
    /// Coupures tranquilles, entre deux systèmes (0...1).
    var top: Double
    var bottom: Double
    /// Les portées elles-mêmes.
    var staffTop: Double
    var staffBottom: Double
}

/// Trouve les systèmes d'une page à partir de son image, sans rien savoir des notes.
enum SystemFinder {
    /// Largeur d'image conseillée : les lignes de portée y font environ un pixel.
    static let width = 900

    /// - Parameter pixels: luminance, une ligne après l'autre (0 = noir).
    static func detect(pixels: [UInt8], width: Int, height: Int) -> [SystemBand] {
        guard width > 100, height > 100, pixels.count >= width * height else { return [] }
        return pixels.withUnsafeBufferPointer { detect($0, width, height) }
    }

    private static func detect(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ height: Int) -> [SystemBand] {
        let dark = darkness(pixels, width * height)
        let slope = slant(pixels, width, height, dark: dark)
        let ink = rows(pixels, width, height, dark: dark, slope: slope, step: 1)

        // 1. Les lignes de portée : des rangées noires sur presque toute la largeur de la musique.
        let top = ink.sorted(by: >)
        // La cinquième rangée la plus noire : une page peut n’avoir qu’une seule portée.
        let reference = top[4]
        guard reference > width / 3 else { return [] }
        var lines: [Double] = []
        var y = 0
        while y < height {
            guard ink[y] * 2 > reference else { y += 1; continue }
            var end = y
            while end + 1 < height, ink[end + 1] * 2 > reference { end += 1 }
            lines.append(Double(y + end) / 2)
            y = end + 1
        }

        // 2. Les portées : des lignes voisines, régulièrement espacées.
        let gaps = zip(lines, lines.dropFirst()).map { $1 - $0 }.filter { $0 > 2 }.sorted()
        guard let small = gaps.isEmpty ? nil : gaps[gaps.count / 4], small < Double(height) / 25 else { return [] }
        var staves: [(top: Double, bottom: Double)] = []
        var group: [Double] = []
        func close() {
            if let a = group.first, let b = group.last, b - a > small * 2.4, b - a < small * 6.5 { staves.append((a, b)) }
            group = []
        }
        for line in lines {
            if let last = group.last, line - last > small * 2.3 { close() }
            group.append(line)
        }
        close()
        guard !staves.isEmpty else { return [] }

        // 3. Les systèmes : deux portées reliées par une barre verticale vont ensemble.
        var systems = [staves[0]]
        for staff in staves.dropFirst() {
            if joined(pixels, width, height, dark: dark, slope: slope, from: Int(systems[systems.count - 1].bottom) + 2, to: Int(staff.top) - 2) {
                systems[systems.count - 1].bottom = staff.bottom
            } else { systems.append(staff) }
        }

        // 4. Les coupures : la ligne la plus vide entre deux systèmes, la plus centrale à égalité.
        func quiet(_ a: Double, _ b: Double, prefer: Double) -> Double {
            let low = max(Int(a), 0), high = min(Int(b), height - 1)
            guard high > low else { return (a + b) / 2 }
            let r = max(Int(small / 2), 1)
            func cost(_ y: Int) -> Double {
                var near = 0
                for k in max(low, y - r)...min(high, y + r) { near += ink[k] }
                return Double(near) + abs(Double(y) - prefer) / max(b - a, 1) * 3
            }
            return Double((low...high).min { cost($0) < cost($1) } ?? (low + high) / 2)
        }
        let h = Double(height)
        var cuts = [quiet(max(systems[0].top - small * 9, 0), systems[0].top - 1, prefer: systems[0].top - small * 7)]
        for (a, b) in zip(systems, systems.dropFirst()) { cuts.append(quiet(a.bottom + 1, b.top - 1, prefer: (a.bottom + b.top) / 2)) }
        let last = systems[systems.count - 1].bottom
        cuts.append(quiet(last + 1, min(last + small * 9, h - 1), prefer: last + small * 7))
        return systems.indices.map {
            SystemBand(top: cuts[$0] / h, bottom: cuts[$0 + 1] / h, staffTop: systems[$0].top / h, staffBottom: systems[$0].bottom / h)
        }
    }

    /// En dessous de cette luminance, c'est de l'encre : le papier d'un scan est rarement blanc.
    private static func darkness(_ pixels: UnsafeBufferPointer<UInt8>, _ count: Int) -> UInt8 {
        var histogram = [Int](repeating: 0, count: 256)
        for i in stride(from: 0, to: count, by: 7) { histogram[Int(pixels[i])] += 1 }
        var seen = 0, paper = 255
        for level in 0..<256 {
            seen += histogram[level]
            if seen * 14 > count { paper = level; break }
        }
        return UInt8(min(max(paper * 3 / 4, 60), 200))
    }

    /// Encre par rangée, en suivant une pente (en pixels par pixel).
    private static func rows(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ height: Int, dark: UInt8, slope: Double, step: Int) -> [Int] {
        var ink = [Int](repeating: 0, count: height)
        for x in stride(from: 0, to: width, by: step) {
            let shift = Int((slope * Double(x - width / 2)).rounded())
            for y in max(0, -shift)..<min(height, height - shift) where pixels[(y + shift) * width + x] < dark { ink[y] += 1 }
        }
        return ink
    }

    /// De combien la page penche : quand la pente est bonne, les lignes de portée se concentrent sur peu de rangées.
    private static func slant(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ height: Int, dark: UInt8) -> Double {
        var best = (slope: 0.0, score: 0.0)
        // D'abord à grands pas, puis autour du meilleur.
        func sharpness(_ k: Int) {
            let slope = Double(k) / Double(width)
            var score = 0.0
            for n in rows(pixels, width, height, dark: dark, slope: slope, step: 4) { score += Double(n * n) }
            // À peu près égal : on préfère une page droite.
            score *= 1 - Double(abs(k)) * 0.0005
            if score > best.score { best = (slope, score) }
        }
        for k in stride(from: -24, through: 24, by: 3) { sharpness(k) }
        let near = Int((best.slope * Double(width)).rounded())
        for k in [near - 2, near - 1, near + 1, near + 2] { sharpness(k) }
        return best.slope
    }

    /// Une colonne noire traverse-t-elle tout l'espace entre deux portées ?
    private static func joined(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ height: Int, dark: UInt8, slope: Double, from a: Int, to b: Int) -> Bool {
        guard b > a else { return true }
        let needed = Int((Double(b - a + 1) * 0.94).rounded(.up))
        for x in 1..<(width - 1) {
            let shift = Int((slope * Double(x - width / 2)).rounded())
            guard a + shift >= 0, b + shift < height else { continue }
            var n = 0
            for y in a...b {
                // Trois pixels de large : une barre légèrement penchée compte aussi.
                let i = (y + shift) * width + x
                if pixels[i] < dark || pixels[i - 1] < dark || pixels[i + 1] < dark { n += 1 }
            }
            if n >= needed { return true }
        }
        return false
    }
}

/// Où couper l'écran en demi-page. forScore demande de le régler à la main, page par page.
enum HalfCut {
    /// - Parameters:
    ///   - current: systèmes de la page qu'on finit (elle reste visible en bas).
    ///   - next: systèmes de la page qui vient (elle apparaît en haut).
    /// Les hauteurs sont celles de l'écran (0...1).
    static func best(current: [ClosedRange<Double>], next: [ClosedRange<Double>]) -> Double {
        guard !current.isEmpty || !next.isEmpty else { return 0.5 }
        func hurt(_ y: Double, _ bands: [ClosedRange<Double>]) -> Double {
            guard let b = bands.first(where: { $0.lowerBound < y && y < $0.upperBound }) else { return 0 }
            return min(y - b.lowerBound, b.upperBound - y) / max(b.upperBound - b.lowerBound, 0.001)
        }
        var best = (y: 0.5, cost: Double.infinity)
        for step in 0...200 {
            let y = 0.3 + 0.4 * Double(step) / 200
            // Couper la ligne qu'on joue encore est le pire ; couper celle du haut gêne moins.
            let a = hurt(y, current), b = hurt(y, next)
            let cost = (a > 0 ? 2 + a : 0) + (b > 0 ? 0.8 + b : 0) + abs(y - 0.5) * 1.5
            if cost < best.cost { best = (y, cost) }
        }
        return best.y
    }
}
