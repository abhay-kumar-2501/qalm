import AppKit
import QuickLookThumbnailing

/// File thumbnails through `QLThumbnailGenerator` (design spec 2.5): async, cancellable, an LRU
/// of 24, `.thumbnail` representation with the Finder icon as fallback. Only the panel that is
/// on screen holds requests; `removeAll()` on close.
@MainActor public final class ThumbnailLoader {
    public static let shared = ThumbnailLoader()
    public let capacity: Int
    private var images: [String: NSImage] = [:]
    private var order: [String] = []

    public init(capacity: Int = 24) { self.capacity = capacity }

    /// A thumbnail at most `size` points on its long side (64 for rows, 512 for previews).
    /// Falls back to the file's icon; nil only when cancelled.
    public func thumbnail(for url: URL, size: CGFloat, scale: CGFloat = 2) async -> NSImage? {
        // Scale is part of the key: a 1× render must not be served to a 2× display.
        let key = "\(url.path)#\(Int(size))@\(Int(scale))"
        if let image = images[key] {
            touch(key)
            return image
        }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: size, height: size),
                                                   scale: scale, representationTypes: .thumbnail)
        let box = RequestBox(request: request)
        let image: NSImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<NSImage?, Never>) in
                QLThumbnailGenerator.shared.generateBestRepresentation(for: box.request) { representation, _ in
                    continuation.resume(returning: representation?.nsImage)
                }
            }
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(box.request)
        }
        guard !Task.isCancelled else { return nil }
        let result = image ?? IconCache.shared.icon(forFile: url)
        insert(result, for: key)
        return result
    }

    public func removeAll() {
        images.removeAll()
        order.removeAll()
    }

    public var count: Int { images.count }

    private func touch(_ key: String) {
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
    }

    private func insert(_ image: NSImage, for key: String) {
        images[key] = image
        touch(key)
        while order.count > capacity { images.removeValue(forKey: order.removeFirst()) }
    }
}

/// `QLThumbnailGenerator.Request` is immutable once made; the box lets the cancellation handler
/// name it.
private struct RequestBox: @unchecked Sendable {
    let request: QLThumbnailGenerator.Request
}
