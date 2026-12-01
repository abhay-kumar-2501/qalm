import AppKit

/// File and app icons from `NSWorkspace`, cached (at most 200 entries, least recently used out).
@MainActor public final class IconCache {
    public static let shared = IconCache()
    public let capacity: Int
    private var images: [String: NSImage] = [:]
    private var order: [String] = []

    public init(capacity: Int = 200) { self.capacity = capacity }

    public func icon(forFile url: URL) -> NSImage {
        let key = url.path
        if let image = images[key] {
            if let i = order.firstIndex(of: key) { order.remove(at: i) }
            order.append(key)
            return image
        }
        let image = NSWorkspace.shared.icon(forFile: key)
        images[key] = image
        order.append(key)
        if order.count > capacity {
            let evicted = order.removeFirst()
            images.removeValue(forKey: evicted)
        }
        return image
    }

    public func removeAll() {
        images.removeAll()
        order.removeAll()
    }
}
