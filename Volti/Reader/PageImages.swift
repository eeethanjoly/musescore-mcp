import UIKit

/// Réserve d'images de pages, partagée par le lecteur : la page suivante est toujours déjà dessinée.
@MainActor
final class PageImages {
    let document: ScoreDocument
    private let cache = NSCache<Key, UIImage>()
    private var running: [ScoreDocument.Request: Task<UIImage?, Never>] = [:]

    private final class Key: NSObject {
        let value: AnyHashable
        init(_ value: AnyHashable) { self.value = value }
        override var hash: Int { value.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key)?.value == value }
    }

    init(document: ScoreDocument) {
        self.document = document
        // Une page plein écran pèse environ 20 Mo. On reste loin de la limite des petits iPad.
        let memory = ProcessInfo.processInfo.physicalMemory
        cache.totalCostLimit = Int(min(memory / 12, 420_000_000))
    }

    func cached(_ r: ScoreDocument.Request) -> UIImage? { cache.object(forKey: Key(r)) }

    func image(_ r: ScoreDocument.Request) async -> UIImage? {
        if let hit = cached(r) { return hit }
        if let task = running[r] { return await task.value }
        let document = document
        let task = Task(priority: .userInitiated) { await document.render(r) }
        running[r] = task
        let image = await task.value
        running[r] = nil
        if let image { cache.setObject(image, forKey: Key(r), cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4)) }
        return image
    }

    func cachedInk(_ r: InkRenderer.Request) -> UIImage? { cache.object(forKey: Key(r)) }

    func ink(_ r: InkRenderer.Request) async -> UIImage? {
        if let hit = cachedInk(r) { return hit }
        let image = await Task.detached(priority: .userInitiated) { InkRenderer.image(r) }.value
        if let image { cache.setObject(image, forKey: Key(r), cost: Int(image.size.width * image.size.height * 4)) }
        return image
    }

    func forget() { cache.removeAllObjects() }
}
