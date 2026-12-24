import Foundation

/// Devine titre et compositeur à partir d'un nom de fichier.
enum TitleGuess {
    struct Result: Equatable, Sendable { var title: String; var composer: String }

    private static let composers: [String] = [
        "Albéniz", "Albinoni", "Bach", "Bartók", "Beethoven", "Berlioz", "Bizet", "Brahms", "Bruckner", "Burgmüller",
        "Chopin", "Clementi", "Corelli", "Couperin", "Czerny", "Debussy", "Diabelli", "Dvořák", "Einaudi", "Fauré",
        "Franck", "Gershwin", "Grieg", "Haendel", "Handel", "Haydn", "Joplin", "Kuhlau", "Liszt", "Mahler",
        "Mendelssohn", "Monteverdi", "Mozart", "Moussorgski", "Mussorgsky", "Pachelbel", "Paganini", "Petzold",
        "Piazzolla", "Poulenc", "Prokofiev", "Purcell", "Rachmaninov", "Rachmaninoff", "Rameau", "Ravel", "Rodrigo",
        "Rossini", "Saint-Saëns", "Satie", "Scarlatti", "Schubert", "Schumann", "Scriabine", "Shostakovich",
        "Sibelius", "Sor", "Strauss", "Stravinsky", "Tárrega", "Tchaïkovski", "Tchaikovsky", "Telemann", "Tiersen",
        "Verdi", "Villa-Lobos", "Vivaldi", "Wagner", "Yiruma", "Zimmer"]

    static func from(fileName: String) -> Result {
        var name = (fileName as NSString).deletingPathExtension
        if name.lowercased() == ".pdf" { name = "" }
        name = name.replacingOccurrences(of: "_", with: " ")
        name = name.removingPercentEncoding ?? name
        // Restes de téléchargement : « (1) », « - copie », « IMSLP12345-PMLP678- ».
        name = name.replacingOccurrences(of: #"^IMSLP\d+[-_ ]*(PMLP\d+[-_ ]*)?"#, with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: #"\s*\(\d+\)\s*$"#, with: "", options: .regularExpression)
        name = name.replacingOccurrences(of: #"\s*-\s*(copie|copy)\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return Result(title: "Sans titre", composer: "") }

        for separator in [" - ", " – ", " — "] {
            let parts = name.components(separatedBy: separator)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard parts.count >= 2, let first = parts.first, let last = parts.last else { continue }
            if isComposer(first) { return Result(title: parts.dropFirst().joined(separator: " - "), composer: first) }
            if isComposer(last) { return Result(title: parts.dropLast().joined(separator: " - "), composer: last) }
        }
        return Result(title: capitalizedFirst(name), composer: "")
    }

    private static func isComposer(_ text: String) -> Bool {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let words = Set(folded.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-")).inverted))
        guard words.count <= 5 else { return false }
        return composers.contains { words.contains($0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)) }
    }

    private static func capitalizedFirst(_ s: String) -> String {
        guard let f = s.first, f.isLowercase else { return s }
        return f.uppercased() + s.dropFirst()
    }
}

extension String {
    /// Pour chercher et trier sans se soucier des accents ni des majuscules.
    var searchable: String { folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr")) }

    /// « La Mer » se range à M, « L'Hiver » à H.
    var sortKey: String {
        var s = searchable.trimmingCharacters(in: .whitespacesAndNewlines)
        for article in ["les ", "le ", "la ", "l'", "l’", "the ", "un ", "une "] where s.hasPrefix(article) && s.count > article.count {
            s.removeFirst(article.count)
            break
        }
        return s
    }
}
