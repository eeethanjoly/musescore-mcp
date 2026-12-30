import Foundation

/// Une entrée de sommaire : un titre et la page où il commence.
struct IndexEntry: Hashable, Sendable {
    var title: String
    /// 1 = première page.
    var page: Int
    var endPage: Int?
}

/// L'index d'un recueil, tiré d'un tableur (CSV) ou d'un simple texte.
enum IndexFile {
    /// Accepte virgule, point-virgule ou tabulation, avec ou sans ligne de titres. Sans tableur : « Autumn Leaves … 23 ».
    static func read(_ text: String) -> [IndexEntry] {
        let lines = text.replacingOccurrences(of: "\u{FEFF}", with: "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let sample = lines.split(separator: "\n").prefix(40)
        func columns(_ mark: Character) -> Int { sample.filter { $0.contains(mark) }.count }
        let mark = ["\t", ";", ","].map(Character.init).max { columns($0) < columns($1) } ?? ","
        let rows = columns(mark) * 2 >= max(sample.count, 1) ? table(lines, mark) : lines.split(separator: "\n").map { trailing(String($0)) }
        guard let head = rows.first else { return [] }

        // Les colonnes, d'après la ligne de titres si elle existe, sinon d'après leur contenu.
        var title: Int?, start: Int?, end: Int?
        for (i, name) in head.map(\.searchable).enumerated() where Int(name) == nil {
            if title == nil, ["title", "titre", "name", "nom", "morceau", "song"].contains(where: name.hasPrefix) { title = i }
            else if end == nil, ["end", "fin", "last", "derniere", "page de fin", "au"].contains(where: name.hasPrefix) { end = i }
            else if start == nil, ["page", "start", "debut", "first", "premiere"].contains(where: name.hasPrefix) { start = i }
        }
        let hasHead = title != nil && start != nil
        let body = hasHead ? Array(rows.dropFirst()) : rows
        if !hasHead {
            func numbers(_ c: Int) -> Int { body.filter { $0.indices.contains(c) && Int($0[c]) != nil }.count }
            let numeric = (0..<(rows.map(\.count).max() ?? 0)).filter { numbers($0) * 2 > body.count }
            start = numeric.first
            end = numeric.dropFirst().first
            title = (0..<(rows.map(\.count).max() ?? 0)).first { !numeric.contains($0) }
        }
        guard let title, let start else { return [] }
        return body.compactMap { row in
            guard row.indices.contains(title), row.indices.contains(start), let page = Int(row[start]), page > 0, page < 100_000 else { return nil }
            let name = row[title].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let last = end.flatMap { row.indices.contains($0) ? Int(row[$0]) : nil }
            return IndexEntry(title: name, page: page, endPage: last.flatMap { $0 >= page ? $0 : nil })
        }
    }

    private static func trailing(_ line: String) -> [String] {
        let clean = line.trimmingCharacters(in: .whitespaces)
        let digits = clean.reversed().prefix(while: \.isNumber).count
        guard digits > 0 else { return [clean] }
        let name = clean.dropLast(digits).trimmingCharacters(in: CharacterSet(charactersIn: " .…-–_\u{00A0}"))
        return [name, String(clean.suffix(digits))]
    }

    /// Lecture d'un tableau : les guillemets protègent séparateurs et retours à la ligne.
    private static func table(_ text: String, _ mark: Character) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], cell = "", quoted = false
        func close(_ cells: [String]) { if cells.contains(where: { !$0.isEmpty }) { rows.append(cells) } }
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i], next = text.index(after: i)
            if quoted {
                if c == "\"" {
                    if next < text.endIndex, text[next] == "\"" { cell.append(c); i = text.index(after: next); continue }
                    quoted = false
                } else { cell.append(c) }
            } else if c == "\"", cell.allSatisfy(\.isWhitespace) { quoted = true; cell = "" }
            else if c == mark { row.append(cell.trimmingCharacters(in: .whitespaces)); cell = "" }
            else if c == "\n" { close(row + [cell.trimmingCharacters(in: .whitespaces)]); row = []; cell = "" }
            else { cell.append(c) }
            i = next
        }
        close(row + [cell.trimmingCharacters(in: .whitespaces)])
        return rows
    }
}

extension Score {
    /// Ajoute les morceaux d'un sommaire comme signets. Chacun s'arrête où commence le suivant.
    /// - Parameter offset: décalage entre le numéro imprimé et la page du PDF.
    /// - Returns: nombre de signets ajoutés.
    @discardableResult
    mutating func addBookmarks(_ entries: [IndexEntry], offset: Int = 0) -> Int {
        // Les numéros visent le PDF d'origine, même si les pages ont été réordonnées depuis.
        var place: [Int: Int] = [:]
        for (i, p) in pages.enumerated() { if let s = p.source, place[s] == nil { place[s] = i } }
        let sorted = entries.enumerated().sorted { $0.element.page == $1.element.page ? $0.offset < $1.offset : $0.element.page < $1.element.page }.map(\.element)
        let known = Set(bookmarks.map { "\($0.title.searchable)|\($0.page)" })
        var added = 0
        for (i, e) in sorted.enumerated() {
            guard let at = place[e.page + offset - 1] else { continue }
            let id = pages[at].id
            guard !known.contains("\(e.title.searchable)|\(id)") else { continue }
            var last = e.endPage.flatMap { place[$0 + offset - 1] }
            if last == nil, let next = sorted[(i + 1)...].first(where: { $0.page > e.page }), let after = place[next.page + offset - 1] { last = after - 1 }
            bookmarks.append(Bookmark(title: e.title, page: id, endPage: last.map { pages[max($0, at)].id }))
            added += 1
        }
        let order = Dictionary(pages.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        bookmarks = bookmarks.enumerated().sorted { a, b in
            let x = order[a.element.page] ?? 0, y = order[b.element.page] ?? 0
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
        return added
    }
}
