import AppKit

/// File and app icons from `NSWorkspace`, cached in an `NSCache` (at most `capacity` entries).
///
/// `NSCache` gives O(1) hits (the old array LRU did an O(n) `firstIndex` on every hit) and
/// purges itself under memory pressure, so icons never pin memory the system wants back.
@MainActor public final class IconCache {
    public static let shared = IconCache()
    public let capacity: Int
    private let images = NSCache<NSString, NSImage>()

    public init(capacity: Int = 200) {
        self.capacity = capacity
        images.countLimit = capacity
    }

    public func icon(forFile url: URL) -> NSImage {
        let key = url.path as NSString
        if let image = images.object(forKey: key) { return image }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        images.setObject(image, forKey: key)
        return image
    }

    /// The cached icon for `url`, without loading one.
    public func cachedIcon(forFile url: URL) -> NSImage? {
        images.object(forKey: url.path as NSString)
    }

    public func removeAll() {
        images.removeAllObjects()
    }
}
