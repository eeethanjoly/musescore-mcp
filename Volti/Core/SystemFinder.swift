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
    /// Mesures sous un crochet de 1re ou 2e fois, et celles où un crochet commence.
    var voltas: [Int] = []
    var brackets: [Int] = []
}

/// Trouve les systèmes d'une page à partir de son image, sans rien savoir des notes.
enum SystemFinder {
    /// Largeur d'image conseillée. Les systèmes se cherchent sur une image réduite de moitié, les barres sur l'image entière.
    static let width = 1800

    /// - Parameter pixels: luminance, une ligne après l'autre (0 = noir).
    static func detect(pixels: [UInt8], width: Int, height: Int) -> [SystemBand] {
        guard width > 100, height > 100, pixels.count >= width * height else { return [] }
        guard width >= 1400 else { return pixels.withUnsafeBufferPointer { detect($0, width, height, fine: nil) } }
        let w = width / 2, h = height / 2
        var half = [UInt8](repeating: 255, count: w * h)
        return pixels.withUnsafeBufferPointer { p in
            for y in 0..<h { for x in 0..<w {
                let i = y * 2 * width + x * 2
                var sum = Int(p[i])
                sum += Int(p[i + 1])
                sum += Int(p[i + width])
                sum += Int(p[i + width + 1])
                half[y * w + x] = UInt8(sum / 4)
            } }
            return half.withUnsafeBufferPointer { detect($0, w, h, fine: (p, width, height)) }
        }
    }

    private static func detect(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ height: Int,
                               fine: (pixels: UnsafeBufferPointer<UInt8>, width: Int, height: Int)?) -> [SystemBand] {
        let dark = darkness(pixels, width * height)
        let slope = slant(pixels, width, height, dark: dark)
        let ink = rows(pixels, width, height, dark: dark, slope: slope, step: 1)

        // 1. Les lignes de portée : des rangées noires sur presque toute la largeur de la musique.
        let top = ink.sorted(by: >)
        // La cinquième rangée la plus noire : une page peut n’avoir qu’une seule portée.
        let reference = top[4]
        guard reference > width / 6 else { return [] }
        // Une page qui n'a qu'un bout de ligne : on exige alors de vraies portées, pas du texte.
        let isShort = reference <= width / 3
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
            // Des ligatures ou des lignes supplémentaires alignées font une fausse sixième ligne : on garde les cinq plus noires.
            if group.count == 6, let a = group.first, let b = group.last, b - a > small * 4.6 {
                func black(_ y: Double) -> Int { ink[max(Int(y), 0)] }
                if black(a) < black(b) { group.removeFirst() } else { group.removeLast() }
            }
            if let a = group.first, let b = group.last, b - a > small * 2.4, b - a < small * 6.5, !isShort || group.count == 5 { staves.append((a, b)) }
            group = []
        }
        for line in lines {
            if let last = group.last, line - last > small * 2.3 { close() }
            group.append(line)
        }
        close()
        guard !staves.isEmpty else { return [] }
        staves += shortStaves(pixels, width, height, dark: dark, slope: slope, ink: ink, space: small, known: staves)
        staves.sort { $0.top < $1.top }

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
        let sharp = fine ?? (pixels, width, height), zoom = fine == nil ? 1.0 : 2.0
        let ink2 = fine == nil ? dark : darkness(sharp.pixels, sharp.width * sharp.height)
        return systems.indices.map { n in
            let roof = n == 0 ? max(systems[0].top - small * 14, 2) : max(systems[n - 1].bottom + small * 2, systems[n].top - small * 14)
            // Le centre d'un pixel réduit tombe entre deux pixels de la grande image.
            let found = bars(sharp.pixels, sharp.width, sharp.height, dark: ink2, slope: slope,
                             staves: members[n].map { ($0.top * zoom + (zoom - 1) / 2, $0.bottom * zoom + (zoom - 1) / 2) }, space: small * zoom, ceiling: roof * zoom)
            return SystemBand(top: cuts[n] / h, bottom: cuts[n + 1] / h, staffTop: systems[n].top / h, staffBottom: systems[n].bottom / h,
                              bars: found.edges.map { $0 / Double(sharp.width) }, opens: found.opens, closes: found.closes,
                              voltas: found.voltas, brackets: found.brackets)
        }
    }

    /// La dernière ligne d'un morceau s'arrête souvent avant le bord : trop courte pour la première passe.
    /// On cherche cinq traits réguliers, au même écart que les autres portées.
    private static func shortStaves(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ height: Int, dark: UInt8, slope: Double, ink: [Int],
                                    space: Double, known: [(top: Double, bottom: Double)]) -> [(top: Double, bottom: Double)] {
        // L'écart mesuré sur une vraie portée, plus juste que celui des seules lignes voisines.
        let heights = known.map { ($0.bottom - $0.top) / 4 }.sorted()
        let gap = heights[heights.count / 2], need = Int(space * 9)
        guard gap > 2.5 else { return [] }
        /// Plus long trait continu de cette rangée.
        func run(_ y: Int) -> Int {
            var best = 0, now = 0, hole = 0
            for x in 1..<(width - 1) {
                let py = y + Int((slope * Double(x - width / 2)).rounded())
                if py > 0, py + 1 < height, pixels[py * width + x] < dark || pixels[(py - 1) * width + x] < dark || pixels[(py + 1) * width + x] < dark { now += 1; hole = 0; best = max(best, now) }
                else { hole += 1; if hole > 1 { now = 0 } }
            }
            return best
        }
        var found: [(top: Double, bottom: Double)] = []
        var y = Int(gap)
        while y + Int(gap * 4) + 2 < height {
            defer { y += 1 }
            let a = Double(y), b = a + gap * 4
            guard ink[y] > need, ink[y] >= ink[y - 1], ink[y] >= ink[y + 1],
                  !(known + found).contains(where: { $0.top < b + gap * 1.5 && $0.bottom > a - gap * 1.5 }) else { continue }
            let rows = (0...4).map { k -> Int in
                let c = Int((a + Double(k) * gap).rounded())
                return (c - 1...c + 1).max { ink[$0] < ink[$1] } ?? c
            }
            // Cinq traits, et du vide entre eux.
            guard rows.allSatisfy({ ink[$0] > need }), (0..<4).allSatisfy({ k in
                let half: Double = (Double(k) + 0.5) * gap
                let middle = Int((a + half).rounded())
                return ink[middle] * 2 < max(ink[rows[k]], ink[rows[k + 1]])
            }), rows.allSatisfy({ run($0) > need }) else { continue }
            found.append((Double(rows[0]), Double(rows[4])))
            y = rows[4]
        }
        return found
    }

    /// Les barres de mesure d'un système. Une barre traverse chaque portée de part en part, sans note collée contre elle ;
    /// une queue de note, elle, dépasse la portée ou s'arrête avant.
    /// - Parameter ceiling: jusqu'où chercher les crochets de 1re et 2e fois, au-dessus de la ligne.
    private static func bars(_ pixels: UnsafeBufferPointer<UInt8>, _ width: Int, _ height: Int, dark: UInt8, slope rawSlope: Double,
                             staves rough: [(top: Double, bottom: Double)], space rawSpace: Double, ceiling: Double) -> (edges: [Double], opens: [Int], closes: [Int], voltas: [Int], brackets: [Int]) {
        guard let a = rough.first, let z = rough.last else { return ([], [], [], [], []) }
        let middle = (a.top + z.bottom) / 2
        // L'écart entre deux lignes de portée, mesuré sur les portées elles-mêmes, et l'épaisseur d'un trait fin.
        let sizes: [Double] = rough.map { $0.bottom - $0.top }.sorted()
        let measured: Double = sizes[sizes.count / 2] / 4
        let space = measured > rawSpace * 0.6 ? measured : rawSpace
        let px = max(Int((space / 7.5).rounded()), 1)
        var slope = rawSlope
        /// Encre au point (x, y) de la page redressée, à un pixel près en largeur.
        func ink(_ x: Int, _ y: Int, wide: Bool) -> Bool {
            let cx = x - Int((slope * (Double(y) - middle)).rounded()), cy = y + Int((slope * Double(x - width / 2)).rounded())
            guard cx > 0, cx + 1 < width, cy >= 0, cy < height else { return false }
            let i = cy * width + cx
            if pixels[i] < dark { return true }
            guard wide else { return false }
            for k in 1...px { if isDark(i, -k) || isDark(i, k) { return true } }
            return false
        }
        func isDark(_ i: Int, _ k: Int) -> Bool { i + k >= 0 && i + k < width * height && pixels[i + k] < dark }
        func weight(_ y: Int) -> Int { stride(from: width / 20, to: width * 19 / 20, by: 3).reduce(0) { $0 + (ink($1, y, wide: false) ? 1 : 0) } }
        // Sur la grande image, on affine la pente de cette ligne-ci, puis chaque portée se recale sur ses vraies lignes.
        if px > 1 {
            var best = (slope: rawSlope, score: -1.0)
            for k in -8...8 {
                slope = rawSlope + Double(k) * 0.4 / Double(width)
                var score = -Double(abs(k)) * 0.5
                for y in [a.top, a.bottom, z.top, z.bottom] {
                    let c = Int(y.rounded())
                    score += Double((c - 4...c + 4).map(weight).max() ?? 0)
                }
                if score > best.score { best = (slope, score) }
            }
            slope = best.slope
        }
        let staves = px == 1 ? rough : rough.map { s in
            func settle(_ y: Double) -> Double {
                let c = Int(y.rounded())
                let all = (c - 3...c + 3).map { ($0, weight($0)) }, best = all.map(\.1).max() ?? 0
                let near = all.filter { $0.1 * 10 >= best * 7 }.map { Double($0.0) }
                return near.isEmpty ? y : near.reduce(0, +) / Double(near.count)
            }
            return (settle(s.top), settle(s.bottom))
        }
        let first = staves[0], last = staves[staves.count - 1]
        func filled(_ x: Int, _ a: Double, _ b: Double, wide: Bool) -> Double {
            let low = Int(a.rounded()), high = Int(b.rounded())
            guard high > low else { return 0 }
            var n = 0
            for y in low...high where ink(x, y, wide: wide) { n += 1 }
            return Double(n) / Double(high - low + 1)
        }

        // Où commence et où finit la portée du haut : trois lignes sur cinq suffisent, une photocopie en efface des bouts.
        let step: Double = (first.bottom - first.top) / 4
        let lines = (0...4).map { (k: Int) -> Int in Int((first.top + Double(k) * step).rounded()) }
        func onStaff(_ x: Int) -> Bool { lines.reduce(0) { n, line in n + ((line - px...line + px).contains { ink(x, $0, wide: false) } ? 1 : 0) } >= 3 }
        var run = 0, hole = 0, left: Int?, right = 0
        for x in 1..<(width - 1) {
            if onStaff(x) { run = (Double(hole) > space * 0.6 ? 0 : run + hole) + 1; hole = 0 } else { hole += 1 }
            guard hole == 0, run >= Int(space * 4) else { continue }
            if left == nil { left = x - run + 1 }
            right = x
        }
        guard let left, Double(right - left) > space * 8 else { return ([], [], [], [], []) }

        let side = max(Int((space * 0.55).rounded()), 3 * px)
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
                    guard dot(1.5), dot(2.5), dark(0.5, at) < 0.2, dark(3.5, at) < 0.2 else { return false }
                    // Un point est petit : rien juste après, ni juste avant s'il est loin de la barre. Une tête de note est bien plus large.
                    let after = at + sign * gap * 0.6, before = at - sign * gap * 0.5
                    return [1.5, 2.5].allSatisfy { dark($0, after) < 0.4 && (d < gap * 1.4 || dark($0, before) < 0.5) }
                }
            }
        }
        /// Une tête de note, pleine ou creuse, ou une ligature collée contre ce trait.
        func carriesNote(_ a: Int, _ b: Int) -> Bool {
            let gap = (first.bottom - first.top) / 4
            for sign in [-1, 1] where !dots(Double(sign < 0 ? a : b), Double(sign)) {
                let from = sign < 0 ? a : b
                // L'autre trait d'une double barre n'est pas une note.
                let columns = (2 * px...max(Int((gap * 0.4).rounded()), 3 * px)).filter { filled(from + sign * $0, first.top, first.bottom, wide: false) < 0.8 }
                guard !columns.isEmpty else { continue }
                // Interligne par interligne, et juste au-dessus et au-dessous ; les lignes elles-mêmes ne disent rien.
                for k in -1...4 {
                    let low: Double = Double(k) + (k < 0 ? 0.55 : 0.2), high: Double = Double(k) + (k > 3 ? 0.45 : 0.8)
                    let rows = Int((first.top + low * gap).rounded(.up))...Int((first.top + high * gap).rounded(.down))
                    var n = 0, all = 0
                    for y in rows { for d in columns { all += 1; if ink(from + sign * d, y, wide: false) { n += 1 } } }
                    if n * 3 > all { return true }
                }
            }
            return false
        }
        /// Encre de haut en bas près de cet endroit, en colonnes : une barre de reprise a un trait fin et un gros.
        func weight(near x: Double) -> Int {
            (Int(x - space * 1.3)...Int(x + space * 1.3)).count { c in staves.allSatisfy { filled(c, $0.top, $0.bottom, wide: false) > 0.85 } }
        }
        // Une barre pâle a des trous ; à plusieurs portées, la même colonne doit traverser partout, on peut être moins strict.
        let solid = staves.count > 1 ? 0.88 : 0.93
        var found: [Double] = []
        var header = Double(left) + space * 10, opening: Double?
        var x = left + Int(space)
        while x < right {
            let whole = staves.allSatisfy { filled(x, $0.top, $0.bottom, wide: true) > solid }
            guard whole else { x += 1; continue }
            var end = x
            while end + 1 < right, staves.allSatisfy({ filled(end + 1, $0.top, $0.bottom, wide: true) > solid }) { end += 1 }
            defer { x = end + 1 }
            // Un pâté de notes ou de ligatures est plus large qu'une barre, même épaisse.
            guard Double(end - x) < space * 1.6 else { continue }
            let center = (x + end) / 2
            // Rien contre la barre, à part les lignes de la portée.
            // Deux points de mesure de chaque côté : l'autre trait d'une double barre n'en couvre qu'un.
            func clear(_ s: (top: Double, bottom: Double), _ sign: Int, _ from: Int) -> Double {
                min(filled(from + sign * side, s.top, s.bottom, wide: false), filled(from + sign * (side + 3 * px), s.top, s.bottom, wide: false))
            }
            let beside = staves.map { clear($0, -1, x) + clear($0, 1, end) }.reduce(0, +) / Double(staves.count)
            guard beside < 0.95 else { continue }
            // Une seule portée : la barre s'arrête net en haut et en bas.
            if staves.count == 1 {
                // Une queue de note fait presque la même longueur : elle déborde un peu, ou porte une tête ou une ligature.
                func beyond(_ y: Double, _ sign: Int) -> Int {
                    var n = 0
                    while n < Int(space), ink(center, Int(y.rounded()) + sign * (n + 1), wide: true) { n += 1 }
                    return n
                }
                // Une blanche posée dans le premier ou le dernier interligne : sa queue s'arrête juste avant la ligne du bord.
                let edge = space * 0.45, line = Double(px)
                func reaches(_ a: Double, _ b: Double) -> Bool { (center - 1...center + 1).contains { filled($0, a, b, wide: false) > 0.7 } }
                guard reaches(first.top + line, first.top + edge), reaches(last.bottom - edge, last.bottom - line) else { continue }
                guard max(beyond(first.top, -1), beyond(last.bottom, 1)) <= max(Int((space * 0.42).rounded()), 2 * px), !carriesNote(x, end) else { continue }
            }
            found.append(Double(center))
            // Une grosse barre de reprise juste après la clé : la musique ne commence qu'ensuite.
            if Double(end - x) >= space * 0.35, Double(center - left) < space * 14 { header = Double(end) + space * 2; opening = Double(center) }
        }
        // Au piano, les barres relient les portées ; un accord ou un chiffrage aligné sur les deux, non.
        if staves.count > 1 {
            let crossing = found.filter { x in
                zip(staves, staves.dropFirst()).contains { filled(Int(x), $0.bottom + 2 * Double(px), $1.top - 2 * Double(px), wide: true) > solid }
            }
            if crossing.count * 2 >= found.count { found = crossing }
        }
        // Clé, armure et chiffrage : aucune mesure ne tient dans si peu de place.
        found.removeAll { $0 < header }
        // Doubles barres, barres de reprise : une seule limite.
        var edges = [Double(left)]
        for b in found where b - edges[edges.count - 1] > space * 3.2 { edges.append(b) }
        if Double(right) - edges[edges.count - 1] > space * 3.2 { edges.append(Double(right)) } else if edges.count > 1 { edges[edges.count - 1] = Double(right) }

        // Sur une photocopie floue, même les barres simples s'épaississent : on compare aux autres de la ligne.
        let weights = edges.dropFirst().map { weight(near: $0) }.filter { $0 > 0 }.sorted()
        let usual = weights.isEmpty ? 1 : weights[(weights.count - 1) / 2]
        func isHeavy(near x: Double) -> Bool {
            let here = weight(near: x)
            return Double(here) >= max(space * 0.4, 3 * Double(px)) && (here > usual || edges.count < 4)
        }
        let opens = edges.indices.dropLast().filter { i in
            let x = i == 0 ? opening ?? -1000 : edges[i]
            return x > 0 && isHeavy(near: x) && dots(x, 1)
        }
        let closes = edges.indices.dropFirst().filter { isHeavy(near: edges[$0]) && dots(edges[$0], -1) }.map { $0 - 1 }

        // Les crochets : un trait fin, bien droit, tout le long de la mesure, avec un petit retour vers le bas au début.
        // Sur une photocopie ils sont plus pâles que tout le reste : on compare chaque bout de trait au papier juste au-dessus et au-dessous.
        var voltas: [Int] = [], brackets: [Int] = []
        func light(_ x: Int, _ y: Int) -> Int {
            let cx = x - Int((slope * (Double(y) - middle)).rounded()), cy = y + Int((slope * Double(x - width / 2)).rounded())
            return cx >= 0 && cx < width && cy >= 0 && cy < height ? Int(pixels[cy * width + cx]) : 255
        }
        let low = Int(ceiling.rounded()), high = Int(first.top - space * 1.1), piece = max(6 * px, 8)
        guard low < high else { return (edges, Array(opens), closes, [], []) }
        var sample: [Int] = []
        for y in stride(from: low, to: high, by: 2) { for x in stride(from: left, to: right, by: 11) { sample.append(light(x, y)) } }
        sample.sort()
        let paper = sample.isEmpty ? 255 : sample[sample.count / 2]
        let pale = max((paper - Int(dark)) * 2 / 5, 7)
        /// Un bout de trait couché ou debout, nettement plus sombre que le papier des deux côtés.
        func stroke(_ x: Int, _ y: Int, upright: Bool, length: Int) -> Bool {
            func mean(_ off: Int) -> Int {
                var sum = 0
                for d in 0..<length { sum += upright ? light(x + off, y + d) : light(x + d, y + off) }
                return sum / length
            }
            return (-px...px).contains { k in
                let here = mean(k) + pale
                return here < mean(k - 4 * px) && here < mean(k + 4 * px)
            }
        }
        for i in edges.indices.dropLast() {
            // En début de ligne, le crochet commence après la clé et l'armure.
            let a = edges[i], b = edges[i + 1], from = Int(i == 0 ? max(a + (b - a) * 0.5, min(header + space, b - space * 4)) : a + space * 1.5), to = Int(b - space * 1.5)
            guard to - from > Int(space * 2) else { continue }
            let parts = Array(stride(from: from, through: to - piece, by: piece))
            let y = (low...high).first { y in
                var gaps = 0
                // Un accord, un doigté ou une liaison peut toucher le trait ici ou là.
                for x in parts where !stroke(x, y, upright: false, length: piece) { gaps += 1; if gaps * 20 > parts.count { return false } }
                return true
            }
            guard let y else { continue }
            voltas.append(i)
            let near = Int(a - space * 1.5)...Int(a + space * (i == 0 ? 15 : 2.5))
            if near.contains(where: { x in
                stride(from: y + 2 * px, through: y + Int(space * 0.9) - piece / 2, by: max(piece / 2, 1)).allSatisfy { stroke(x, $0, upright: true, length: piece) }
                    && (2 * px...max(Int(space * 0.6), 3 * px)).contains { !stroke(x - $0 - 4 * px, y, upright: false, length: 4 * px) }
            }) { brackets.append(i) }
        }
        return (edges, Array(opens), closes, voltas, brackets)
    }

    /// En dessous de cette luminance, c'est de l'encre. Entre le gris du papier et celui de l'encre, nettement plus près du papier :
    /// sur une photocopie floue, les lignes fines de la portée sont bien plus pâles que les notes.
    private static func darkness(_ pixels: UnsafeBufferPointer<UInt8>, _ count: Int) -> UInt8 {
        var histogram = [Int](repeating: 0, count: 256), total = 0
        for i in stride(from: 0, to: count, by: 7) { histogram[Int(pixels[i])] += 1; total += 1 }
        func level(_ share: Double) -> Double {
            var seen = 0
            for l in 0..<256 { seen += histogram[l]; if Double(seen) >= Double(total) * share { return Double(l) } }
            return 255
        }
        let paper = level(0.5), ink = level(0.01), grain = paper - level(0.25)
        return UInt8(min(max(paper - max((paper - ink) * 0.27, grain * 4, 12), 40), 200))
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
