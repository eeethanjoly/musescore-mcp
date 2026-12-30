import Foundation

/// Une ligne de musique dans la page : du premier au dernier trait de portée, et l'espace libre autour.
struct SystemBand: Codable, Hashable, Sendable {
    /// Coupures tranquilles, entre deux systèmes (0...1).
    var top: Double
    var bottom: Double
    /// Les portées elles-mêmes.
    var staffTop: Double
    var staffBottom: Double
    /// Bords des mesures, de gauche à droite (0...1) : le début de la ligne, chaque barre, la fin.
    var bars: [Double] = []
    /// Mesures de cette ligne qui commencent, ou finissent, par une barre de reprise.
    var opens: [Int] = []
    var closes: [Int] = []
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
        let members = systems.map { s in staves.filter { $0.top >= s.top - 1 && $0.bottom <= s.bottom + 1 } }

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
            let found = bars(pixels, width, height, dark: dark, slope: slope, staves: members[$0], space: small)
            return SystemBand(top: cuts[$0] / h, bottom: cuts[$0 + 1] / h, staffTop: systems[$0].top / h, staffBottom: systems[$0].bottom / h,
                              bars: found.edges.map { $0 / Double(width) }, opens: found.opens, closes: found.closes)
        }
    }

    /// Les barres de mesure d'un système. Une barre traverse chaque portée de part en part, sans note collée contre elle ;
    /// une queue de note, elle, dépasse la portée ou s'arrête avant.
    private static func bars(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ height: Int, dark: UInt8, slope: Double,
                             staves: [(top: Double, bottom: Double)], space: Double) -> (edges: [Double], opens: [Int], closes: [Int]) {
        guard let first = staves.first, let last = staves.last else { return ([], [], []) }
        let middle = (first.top + last.bottom) / 2
        /// Encre au point (x, y) de la page redressée, à un pixel près en largeur.
        func ink(_ x: Int, _ y: Int, wide: Bool) -> Bool {
            let px = x - Int((slope * (Double(y) - middle)).rounded()), py = y + Int((slope * Double(x - width / 2)).rounded())
            guard px > 0, px + 1 < width, py >= 0, py < height else { return false }
            let i = py * width + px
            return pixels[i] < dark || (wide && (pixels[i - 1] < dark || pixels[i + 1] < dark))
        }
        func filled(_ x: Int, _ a: Double, _ b: Double, wide: Bool) -> Double {
            let low = Int(a.rounded()), high = Int(b.rounded())
            guard high > low else { return 0 }
            var n = 0
            for y in low...high where ink(x, y, wide: wide) { n += 1 }
            return Double(n) / Double(high - low + 1)
        }

        // Où commence et où finit la portée du haut.
        let line = Int(first.top.rounded())
        func onStaff(_ x: Int) -> Bool { (line - 2...line + 2).contains { ink(x, $0, wide: false) } }
        var run = 0, left: Int?, right = 0
        for x in 1..<(width - 1) {
            if onStaff(x) { run += 1 } else { run = 0 }
            if run >= Int(space * 4) { if left == nil { left = x - run + 1 }; right = x }
        }
        guard let left, Double(right - left) > space * 8 else { return ([], [], []) }

        let side = max(Int((space * 0.55).rounded()), 3)
        var found: [Double] = []
        var header = Double(left) + space * 10, opening: Double?
        var x = left + Int(space)
        while x < right {
            let whole = staves.allSatisfy { filled(x, $0.top, $0.bottom, wide: true) > 0.95 }
            guard whole else { x += 1; continue }
            var end = x
            while end + 1 < right, staves.allSatisfy({ filled(end + 1, $0.top, $0.bottom, wide: true) > 0.95 }) { end += 1 }
            defer { x = end + 1 }
            // Un pâté de notes ou de ligatures est plus large qu'une barre, même épaisse.
            guard Double(end - x) < space * 1.6 else { continue }
            let center = (x + end) / 2
            // Rien contre la barre, à part les lignes de la portée.
            // Deux points de mesure de chaque côté : l'autre trait d'une double barre n'en couvre qu'un.
            func clear(_ s: (top: Double, bottom: Double), _ sign: Int, _ from: Int) -> Double {
                min(filled(from + sign * side, s.top, s.bottom, wide: false), filled(from + sign * (side + 3), s.top, s.bottom, wide: false))
            }
            let beside = staves.map { clear($0, -1, x) + clear($0, 1, end) }.reduce(0, +) / Double(staves.count)
            guard beside < 0.95 else { continue }
            // Une seule portée : la barre s'arrête net en haut et en bas.
            if staves.count == 1 {
                let over = max(filled(center, first.top - space * 0.9, first.top - 2.5, wide: true), filled(center, last.bottom + 2.5, last.bottom + space * 0.9, wide: true))
                guard over < 0.7 else { continue }
            }
            found.append(Double(center))
            // Une grosse barre de reprise juste après la clé : la musique ne commence qu'ensuite.
            if Double(end - x) >= space * 0.35, Double(center - left) < space * 14 { header = Double(end) + space * 2; opening = Double(center) }
        }
        // Au piano, les barres relient les portées ; un accord ou un chiffrage aligné sur les deux, non.
        if staves.count > 1 {
            let crossing = found.filter { x in
                zip(staves, staves.dropFirst()).contains { filled(Int(x), $0.bottom + 2, $1.top - 2, wide: true) > 0.95 }
            }
            if crossing.count * 2 >= found.count { found = crossing }
        }
        // Clé, armure et chiffrage : aucune mesure ne tient dans si peu de place.
        found.removeAll { $0 < header }
        // Doubles barres, barres de reprise : une seule limite.
        var edges = [Double(left)]
        for b in found where b - edges[edges.count - 1] > space * 3.2 { edges.append(b) }
        if Double(right) - edges[edges.count - 1] > space * 3.2 { edges.append(Double(right)) } else if edges.count > 1 { edges[edges.count - 1] = Double(right) }

        /// Les deux points d'une reprise, à côté d'une barre : encre dans les deux interlignes du milieu, rien dans les autres.
        func dots(_ x: Double, _ sign: Double) -> Bool {
            staves.allSatisfy { s in
                let gap = (s.bottom - s.top) / 4, reach = max(Int(gap * 0.14), 1)
                func dark(_ row: Double, _ at: Double) -> Double {
                    var n = 0, all = 0
                    for dx in -reach...reach { for dy in -reach...reach { all += 1; if ink(Int(at.rounded()) + dx, Int((s.top + row * gap).rounded()) + dy, wide: false) { n += 1 } } }
                    return Double(n) / Double(all)
                }
                return stride(from: gap * 0.6, through: gap * 2.6, by: 1).contains { d in
                    let at = x + sign * d
                    // Un point n'est large que de deux ou trois pixels : on le cherche aussi un pixel plus haut ou plus bas.
                    func dot(_ row: Double) -> Bool { [0, -1 / gap, 1 / gap].contains { dark(row + $0, at) > 0.6 } }
                    return dot(1.5) && dot(2.5) && dark(0.5, at) < 0.2 && dark(3.5, at) < 0.2
                }
            }
        }
        let opens = edges.indices.dropLast().filter { dots($0 == 0 ? opening ?? -1000 : edges[$0], 1) }
        let closes = edges.indices.dropFirst().filter { dots(edges[$0], -1) }.map { $0 - 1 }
        return (edges, Array(opens), closes)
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
