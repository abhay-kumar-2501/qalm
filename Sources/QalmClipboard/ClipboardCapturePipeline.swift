import AppKit
import Foundation

/// What the monitor read on the main actor, before any heavy work.
enum RawCapture: Sendable, Equatable {
    /// Text, rich text or files: already final, only the hash is left to compute.
    case content(CapturedContent)
    /// PNG bytes straight from the pasteboard, and the other types copied with them.
    case png(Data, extras: [PasteboardRepresentation] = [])
    /// TIFF bytes that still need converting to PNG, the text to record instead if the
    /// conversion fails or the PNG is over the limit, and the other types copied with them.
    case tiff(Data, fallback: CapturedContent?, extras: [PasteboardRepresentation] = [])
}

/// Captured content plus its history hash, ready for `ClipboardStore.add(_:source:now:)`.
/// Only `RawCapture.prepare()` can build one, and it does so after the secret scan, so holding
/// a `PreparedCapture` is proof the content was screened exactly once, off the main actor.
struct PreparedCapture: Sendable, Equatable {
    private(set) var content: CapturedContent
    private(set) var hash: String
    /// `content.extras` encoded for the extras blob, nil when there are none.
    private(set) var extrasData: Data?
    fileprivate init(content: CapturedContent, hash: String, extrasData: Data?) {
        self.content = content
        self.hash = hash
        self.extrasData = extrasData
    }
}

extension RawCapture {
    /// The heavy half of a capture (TIFF to PNG, the image header read, SHA-256). Pure and
    /// thread-safe, so it runs off the main actor. Nil when the payload is over the limits.
    func prepare() -> PreparedCapture? {
        let content: CapturedContent
        switch self {
        case .content(let ready):
            content = ready
        case .png(let png, let extras):
            guard var image = Self.imageContent(png: png) else { return nil }
            image.extras = extras
            content = image
        case .tiff(let tiff, let fallback, let extras):
            if tiff.count <= ClipboardLimits.maxImageBytes * 4,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
               var image = Self.imageContent(png: png) {
                image.extras = extras
                content = image
            } else if let fallback {
                content = fallback
            } else {
                return nil
            }
        }
        // Secrets are dropped here, off the main actor, before any hashing or disk work. Every
        // text form is scanned: the primary text and each text-like extra (HTML, RTF, URL…).
        // `ClipboardStore.add(_ content:)` scans any content that did not come through here.
        guard !ClipboardFilter.looksSecret(content) else { return nil }
        return PreparedCapture(content: content, hash: ClipboardStore.hash(of: content),
                               extrasData: ClipboardStore.encodeExtras(content.extras))
    }

    private static func imageContent(png: Data) -> CapturedContent? {
        guard png.count <= ClipboardLimits.maxImageBytes else { return nil }
        // Header read only (ImageIO properties), not a second full decode of the PNG.
        let detail = ClipboardStore.pixelSize(of: png).map { "\($0.width)×\($0.height)" }
        return CapturedContent(kind: .image, data: png, plain: nil, preview: "Image", detail: detail)
    }
}

/// Runs `RawCapture.prepare` and hands results back on the main actor, in submission order.
@MainActor protocol CapturePipeline: AnyObject {
    func submit(_ raw: RawCapture, apply: @escaping @MainActor @Sendable (PreparedCapture) -> Void)
}

/// Prepares on one serial utility queue and applies on the main queue. The queue is serial and
/// each result is enqueued on main in the order it finished, so history order is copy order
/// even when a large image is followed by a quick text copy.
@MainActor final class BackgroundCapturePipeline: CapturePipeline {
    private let queue = DispatchQueue(label: "qalm.clipboard.capture", qos: .utility)

    func submit(_ raw: RawCapture, apply: @escaping @MainActor @Sendable (PreparedCapture) -> Void) {
        queue.async {
            guard let prepared = raw.prepare() else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { apply(prepared) }
            }
        }
    }
}

/// Prepares and applies synchronously on the caller (tests, and anything that needs the item
/// in the store before `tick()` returns).
@MainActor final class InlineCapturePipeline: CapturePipeline {
    func submit(_ raw: RawCapture, apply: @escaping @MainActor @Sendable (PreparedCapture) -> Void) {
        if let prepared = raw.prepare() { apply(prepared) }
    }
}
