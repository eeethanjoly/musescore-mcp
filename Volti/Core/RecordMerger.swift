import Foundation

/// Fusion à trois versions, champ par champ : si l'un change le titre et l'autre les signets, on garde les deux.
/// Si le même champ a changé des deux côtés, c'est la version de cet appareil qui l'emporte.
enum RecordMerger {
    @Sendable static func merge(base: Data?, local: Data?, remote: Data?) -> Data? {
        // Une modification l'emporte toujours sur une suppression : on ne perd jamais de travail.
        guard let local else { return base == remote ? nil : remote }
        guard let remote else { return base == local ? nil : local }
        guard let l = object(local) else { return remote }
        guard let r = object(remote) else { return local }
        let b = base.flatMap(object) ?? [:]
        var result: [String: Any] = [:]
        for key in Set(l.keys).union(r.keys).union(b.keys) {
            let lv = l[key], rv = r[key], bv = b[key]
            let chosen = same(lv, bv) ? rv : lv
            if let chosen { result[key] = chosen }
        }
        return (try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])) ?? local
    }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?):
            let options: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed]
            guard let x = try? JSONSerialization.data(withJSONObject: a, options: options),
                  let y = try? JSONSerialization.data(withJSONObject: b, options: options) else { return false }
            return x == y
        default: return false
        }
    }
}
