import Foundation

/// Où et quand sonne chaque mesure. Vient de MuseScore : les reprises y sont déjà dépliées.
struct ScoreTiming: Codable, Hashable, Sendable {
    struct Box: Codable, Hashable, Sendable {
        /// Page du PDF (0 = première).
        var page: Int
        /// Cadre de la mesure dans la page (0...1).
        var rect: CropRect
    }

    struct Event: Codable, Hashable, Sendable {
        var time: Double
        var box: Int
    }

    var boxes: [Box]
    var events: [Event]
    /// Fin de la dernière mesure.
    var end: Double

    /// Lit un fichier « .mpos » exporté par MuseScore.
    /// - Parameter pages: taille de chaque page du PDF, en points.
    init?(mpos text: String, pages: [PageGeometry.Size]) {
        var raw: [Int: (page: Int, x: Double, y: Double, w: Double, h: Double)] = [:]
        var order: [Int] = []
        var played: [(id: Int, time: Double)] = []
        for tag in text.split(separator: "<") {
            if tag.hasPrefix("element ") {
                let a = Self.attributes(tag)
                guard let id = a["id"].flatMap({ Int($0) }), let x = a["x"].flatMap(Double.init), let y = a["y"].flatMap(Double.init),
                      let w = a["sx"].flatMap(Double.init), let h = a["sy"].flatMap(Double.init), let page = a["page"].flatMap({ Int($0) }),
                      raw[id] == nil else { continue }
                raw[id] = (page, x, y, w, h)
                order.append(id)
            } else if tag.hasPrefix("event ") {
                let a = Self.attributes(tag)
                if let id = a["elid"].flatMap({ Int($0) }), let ms = a["position"].flatMap(Double.init) { played.append((id, ms / 1000)) }
            }
        }
        guard !order.isEmpty, !played.isEmpty, raw.values.allSatisfy({ pages.indices.contains($0.page) }) else { return nil }

        // MuseScore compte en pixels d'image : l'échelle dépend de la résolution choisie dans ses réglages.
        // 300 points par pouce par défaut ; sinon, on prend celle qui remplit la page comme une vraie partition.
        let right = raw.values.map { ($0.x + $0.w) / pages[$0.page].width }.max() ?? 0
        let bottom = raw.values.map { ($0.y + $0.h) / pages[$0.page].height }.max() ?? 0
        func fits(_ unit: Double) -> Bool { right / unit <= 1.001 && bottom / unit <= 1.001 && right / unit > 0.55 }
        let units = [300.0, 72, 96, 100, 150, 200, 360, 400, 600, 900, 1200].map { $0 / 1.5 }
        guard let unit = fits(units[0]) ? units[0] : units.filter(fits).min(by: { abs(right / $0 - 0.93) < abs(right / $1 - 0.93) }) else { return nil }

        var place: [Int: Int] = [:]
        boxes = order.enumerated().compactMap { i, id in
            guard let b = raw[id] else { return nil }
            place[id] = i
            let size = pages[b.page]
            func short(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
            return Box(page: b.page, rect: CropRect(x: short(b.x / unit / size.width), y: short(b.y / unit / size.height),
                                                    width: short(b.w / unit / size.width), height: short(b.h / unit / size.height)))
        }
        events = played.compactMap { p in place[p.id].map { Event(time: p.time, box: $0) } }.sorted { $0.time < $1.time }
        guard let last = events.last else { return nil }
        let step = events.count > 1 ? last.time - events[events.count - 2].time : 2
        end = last.time + max(step, 0.1)
    }

    /// Mesure jouée à cet instant (rang dans `events`).
    func event(at t: Double) -> Int? {
        guard let first = events.first, t >= first.time - 0.001, t < end else { return nil }
        var low = 0, high = events.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if events[middle].time <= t { low = middle } else { high = middle - 1 }
        }
        return low
    }

    func span(of event: Int) -> ClosedRange<Double> {
        let a = events[event].time
        return a...max(a, event + 1 < events.count ? events[event + 1].time : end)
    }

    /// 0 au début de la mesure, 1 à la fin.
    func progress(at t: Double, in event: Int) -> Double {
        let s = span(of: event)
        return s.upperBound > s.lowerBound ? min(max((t - s.lowerBound) / (s.upperBound - s.lowerBound), 0), 1) : 0
    }

    /// Mesure touchée du doigt, avec un peu de marge en hauteur.
    func box(page: Int, x: Double, y: Double) -> Int? {
        let near = boxes.indices.filter { boxes[$0].page == page && x >= boxes[$0].rect.x && x <= boxes[$0].rect.x + boxes[$0].rect.width }
        func distance(_ i: Int) -> Double { let r = boxes[i].rect; return max(r.y - y, y - r.y - r.height, 0) }
        return near.min { distance($0) < distance($1) }.flatMap { distance($0) < 0.04 ? $0 : nil }
    }

    /// Quand jouer cette mesure : le passage le plus proche de l'instant présent, pour rester dans la bonne reprise.
    func time(of box: Int, near t: Double) -> Double? {
        events.filter { $0.box == box }.map(\.time).min { abs($0 - t) < abs($1 - t) }
    }

    /// La ligne entière autour d'une mesure, pour la travailler en boucle.
    func line(around event: Int) -> ClosedRange<Double> {
        func same(_ i: Int) -> Bool {
            let a = boxes[events[i].box], b = boxes[events[event].box]
            return a.page == b.page && abs(a.rect.y - b.rect.y) < 0.01
        }
        var first = event, last = event
        while first > 0, same(first - 1), events[first - 1].box < events[first].box { first -= 1 }
        while last + 1 < events.count, same(last + 1), events[last + 1].box > events[last].box { last += 1 }
        return events[first].time...span(of: last).upperBound
    }

    private static func attributes(_ tag: Substring) -> [String: String] {
        var found: [String: String] = [:]
        let parts = tag.split(separator: "\"", omittingEmptySubsequences: false)
        var i = 0
        while i + 1 < parts.count {
            let name = parts[i].split(whereSeparator: { $0 == " " || $0 == "=" || $0 == "\n" || $0 == "\t" }).last.map(String.init) ?? ""
            found[name] = String(parts[i + 1])
            i += 2
        }
        return found
    }
}

/// La mesure éclairée à l'écran.
struct FollowMark: Equatable, Sendable {
    var page: UUID
    var rect: CropRect
    var progress: Double
}
