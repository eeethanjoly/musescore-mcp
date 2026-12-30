import CoreSpotlight
import UniformTypeIdentifiers

/// Les partitions se trouvent aussi depuis la recherche de l'iPad.
@MainActor
final class Spotlight {
    private var task: Task<Void, Never>?
    private var indexed: [UUID: String] = [:]

    func refresh(_ library: Library) {
        task?.cancel()
        task = Task { [weak self, weak library] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, let library else { return }
            var now: [UUID: String] = [:]
            for s in library.scores.values { now[s.id] = ([s.title, s.composer] + s.tags + s.bookmarks.map(\.title)).joined(separator: "\n") }
            let changed = now.filter { self.indexed[$0.key] != $0.value }, gone = indexed.keys.filter { now[$0] == nil }
            let items = changed.keys.compactMap { library.scores[$0] }.map { s in
                let a = CSSearchableItemAttributeSet(contentType: .pdf)
                a.title = s.title
                a.contentDescription = s.composer
                a.keywords = s.tags + s.bookmarks.prefix(400).map(\.title)
                return CSSearchableItem(uniqueIdentifier: s.id.uuidString, domainIdentifier: "partitions", attributeSet: a)
            }
            let index = CSSearchableIndex.default()
            if !gone.isEmpty { try? await index.deleteSearchableItems(withIdentifiers: gone.map(\.uuidString)) }
            if !items.isEmpty { try? await index.indexSearchableItems(items) }
            indexed = now
        }
    }
}
