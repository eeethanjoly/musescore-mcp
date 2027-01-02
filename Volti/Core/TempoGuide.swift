import Foundation

/// Suit la partition au métronome : quelle mesure se joue à tel temps, sans aucun enregistrement.
/// Les mesures viennent de MuseScore, ou des barres trouvées dans le PDF.
struct TempoGuide: Equatable, Sendable {
    struct Step: Equatable, Sendable {
        var page: UUID
        var rect: CropRect
        /// Nombre de temps de cette mesure (une levée est plus courte).
        var beats: Double
    }

    enum Moment: Equatable, Sendable {
        /// Avant de commencer : temps restants dans le décompte.
        case counting(Int)
        case playing(step: Int, progress: Double)
        case done
    }

    let steps: [Step]
    /// Première mesure jouée, et le temps du métronome où elle tombe.
    private(set) var first: Int
    private(set) var origin: Double
    /// Mesures répétées sans fin.
    private(set) var loop: ClosedRange<Int>?
    private let starts: [Double]

    init?(steps: [Step], first: Int = 0, countIn: Double) {
        guard steps.indices.contains(first) else { return nil }
        self.steps = steps
        self.first = first
        origin = countIn
        var sum = 0.0
        starts = steps.map { step in defer { sum += max(step.beats, 0.25) }; return sum } + [sum]
    }

    func moment(at beat: Double) -> Moment {
        let elapsed = beat - origin
        if elapsed < 0 { return .counting(Int((-elapsed).rounded(.up))) }
        var place = starts[first] + elapsed
        if let loop, place >= starts[loop.upperBound + 1] {
            let from = starts[loop.lowerBound]
            place = from + (place - starts[loop.upperBound + 1]).truncatingRemainder(dividingBy: starts[loop.upperBound + 1] - from)
        }
        guard place < starts[steps.count] else { return .done }
        var low = 0, high = steps.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= place { low = middle } else { high = middle - 1 }
        }
        return .playing(step: low, progress: min((place - starts[low]) / (starts[low + 1] - starts[low]), 1))
    }

    /// Reprend à une autre mesure, au début de la prochaine mesure du métronome.
    mutating func jump(to step: Int, at beat: Double, beatsPerBar: Int) {
        guard steps.indices.contains(step) else { return }
        let bar = Double(max(beatsPerBar, 1))
        origin = beat < origin ? origin : (beat / bar).rounded(.up) * bar
        first = step
        loop = nil
    }

    /// Répète la ligne où se trouve cette mesure, ou reprend normalement.
    mutating func toggleLoop(around step: Int, at beat: Double) {
        guard steps.indices.contains(step) else { return }
        // Le décompte des temps repart d'ici : rien ne saute au moment où l'on change.
        if case let .playing(now, progress) = moment(at: beat) {
            first = now
            origin = beat - progress * (starts[now + 1] - starts[now])
        }
        if loop != nil { loop = nil; return }
        func same(_ i: Int) -> Bool { steps[i].page == steps[step].page && abs(steps[i].rect.y - steps[step].rect.y) < 0.01 }
        var a = step, b = step
        while a > 0, same(a - 1), steps[a - 1].rect.x < steps[a].rect.x { a -= 1 }
        while b + 1 < steps.count, same(b + 1), steps[b + 1].rect.x > steps[b].rect.x { b += 1 }
        loop = a...b
    }

    /// Même endroit dans une liste plus complète : les pages d'un gros recueil s'analysent au fil de l'eau.
    func moved(to new: [Step]) -> TempoGuide? {
        guard let place = new.firstIndex(of: steps[first]), var guide = TempoGuide(steps: new, first: place, countIn: origin) else { return nil }
        if let loop { guide.loop = (loop.lowerBound + place - first)...(loop.upperBound + place - first) }
        if let l = guide.loop, !new.indices.contains(l.lowerBound) || !new.indices.contains(l.upperBound) { guide.loop = nil }
        return guide
    }

    // MARK: Trouver les mesures

    /// Cadres des mesures d'une page, de gauche à droite et de haut en bas.
    /// - Parameter count: nombre de mesures donné par le musicien, quand la page est illisible pour l'analyse.
    static func measures(in bands: [SystemBand], count: Int? = nil) -> [CropRect] {
        guard !bands.isEmpty else { return [] }
        func box(_ band: SystemBand, _ a: Double, _ b: Double) -> CropRect {
            let margin = (band.staffBottom - band.staffTop) * 0.12
            let top = max(band.staffTop - margin, 0), bottom = min(band.staffBottom + margin, 1)
            return CropRect(x: a, y: top, width: max(b - a, 0.001), height: max(bottom - top, 0.001))
        }
        func even(_ band: SystemBand, _ n: Int) -> [CropRect] {
            let left = band.bars.first ?? 0.07, right = band.bars.last ?? 0.93, step = (right - left) / Double(max(n, 1))
            return (0..<max(n, 0)).map { box(band, left + Double($0) * step, left + Double($0 + 1) * step) }
        }
        let found = bands.map { max($0.bars.count - 1, 0) }
        if let count, count != found.reduce(0, +) || found.contains(0) {
            // Réparties entre les lignes, les plus longues d'abord si le compte ne tombe pas juste.
            let each = count / bands.count, more = count % bands.count
            return bands.enumerated().flatMap { even($1, each + ($0 < more ? 1 : 0)) }
        }
        let known = found.filter { $0 > 0 }.sorted()
        let usual = known.isEmpty ? 4 : known[known.count / 2]
        return zip(bands, found).flatMap { band, n in
            n == 0 ? even(band, usual) : zip(band.bars, band.bars.dropFirst()).map { box(band, $0, $1) }
        }
    }

    /// Ce que disent les barres et les crochets. Rangs dans `measures(in:)`.
    struct Signs: Equatable, Sendable {
        var opens = Set<Int>()
        var closes = Set<Int>()
        /// Mesures sous un crochet de 1re ou 2e fois, et celles où un crochet commence.
        var voltas = Set<Int>()
        var brackets = Set<Int>()

        /// Ajoute les signes d'une page, `past` mesures plus loin.
        mutating func add(_ page: Signs, past: Int) {
            opens.formUnion(page.opens.map { $0 + past })
            closes.formUnion(page.closes.map { $0 + past })
            voltas.formUnion(page.voltas.map { $0 + past })
            brackets.formUnion(page.brackets.map { $0 + past })
        }
    }

    static func signs(in bands: [SystemBand], count: Int? = nil) -> Signs {
        let found = bands.map { max($0.bars.count - 1, 0) }
        // Un compte corrigé à la main, ou une ligne illisible : les rangs ne correspondent plus.
        guard !found.contains(0), count == nil || count == found.reduce(0, +) else { return Signs() }
        var all = Signs(), past = 0
        for (band, n) in zip(bands, found) {
            all.add(Signs(opens: Set(band.opens), closes: Set(band.closes), voltas: Set(band.voltas), brackets: Set(band.brackets)), past: past)
            past += n
        }
        return all
    }

    /// L'ordre joué, chaque reprise faite une fois. Au deuxième passage, on saute les mesures de la 1re fois.
    static func order(count: Int, signs: Signs) -> [Int] {
        var order: [Int] = [], start = 0
        for i in 0..<max(count, 0) {
            if signs.opens.contains(i) { start = i }
            order.append(i)
            guard signs.closes.contains(i) else { continue }
            var end = i + 1
            if signs.voltas.contains(i) {
                end = i
                while end > start, !signs.brackets.contains(end), signs.voltas.contains(end - 1) { end -= 1 }
            }
            order.append(contentsOf: start..<end)
            start = i + 1
        }
        return order
    }

    /// Les mesures d'une partition MuseScore, reprises dépliées.
    /// - Parameter page: page affichée pour une page du PDF, `nil` si elle a été retirée.
    static func steps(from timing: ScoreTiming, beatsPerBar: Int, page: (Int) -> UUID?) -> [Step] {
        let spans = timing.events.indices.map { timing.span(of: $0) }.map { $0.upperBound - $0.lowerBound }
        let usual = spans.sorted()[spans.count / 2]
        return zip(timing.events, spans).compactMap { event, span in
            let box = timing.boxes[event.box]
            guard let id = page(box.page) else { return nil }
            // Une mesure nettement plus courte ou plus longue change de nombre de temps ; un simple ralenti, non.
            let ratio = usual > 0 ? span / usual : 1
            let beats = abs(ratio - 1) < 0.2 ? Double(beatsPerBar) : max((ratio * Double(beatsPerBar)).rounded(), 1)
            return Step(page: id, rect: box.rect, beats: beats)
        }
    }
}
