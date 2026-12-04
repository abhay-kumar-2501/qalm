import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What the monitor read on the main actor, before any heavy work.
enum RawCapture: Sendable, Equatable {
    /// Text, rich text or files: already final, only the hash is left to compute.
    case content(CapturedContent)
    /// PNG bytes straight from the pasteboard, and the other types copied with them. A PNG over
    /// the size limit is scaled down to fit.
    case png(Data, extras: [PasteboardRepresentation] = [])
    /// TIFF (or JPEG or HEIC) bytes that still need converting to PNG, scaled down when the PNG
    /// would be over the limit, the text to record instead if the conversion fails, and the other
    /// types copied with them.
    case tiff(Data, fallback: CapturedContent?, extras: [PasteboardRepresentation] = [])
    /// Too large to keep at all (see `ClipboardLimits`); `prepare()` yields nothing. The monitor
    /// reports it so the panel can say so once.
    case tooLarge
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
    /// `maxImageBytes` is the size an image must fit in (tests pass a small one).
    func prepare(maxImageBytes: Int = ClipboardLimits.maxImageBytes) -> PreparedCapture? {
        let content: CapturedContent
        switch self {
        case .content(let ready):
            content = ready
        case .png(let png, let extras):
            guard var image = Self.imageContent(png: png, maxBytes: maxImageBytes) else { return nil }
            image.extras = extras
            content = image
        case .tooLarge:
            return nil
        case .tiff(let tiff, let fallback, let extras):
            if let png = Self.pngFitting(tiff, limit: maxImageBytes),
               var image = Self.imageContent(png: png, maxBytes: maxImageBytes) {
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

    private static func imageContent(png original: Data, maxBytes: Int) -> CapturedContent? {
        // An over-limit PNG is scaled down rather than dropped.
        guard let png = original.count <= maxBytes ? original : pngFitting(original, limit: maxBytes) else {
            return nil
        }
        // Header read only (ImageIO properties), not a second full decode of the PNG.
        let detail = ClipboardStore.pixelSize(of: png).map { "\($0.width)×\($0.height)" }
        return CapturedContent(kind: .image, data: png, plain: nil, preview: "Image", detail: detail)
    }
}

extension RawCapture {
    /// PNG of `data` (PNG, TIFF, JPEG, HEIC…) within `ClipboardLimits.maxImageBytes`: full size
    /// when it fits, else smaller steps until it does. Nil when the data is not an image or
    /// cannot get small enough. Reads one frame through ImageIO, so a huge image is shrunk while
    /// it is decoded, not decoded in full first.
    static func pngFitting(_ data: Data, limit: Int = ClipboardLimits.maxImageBytes,
                           workingPixels: Int = ClipboardLimits.maxWorkingPixels,
                           rejectPixels: Int = ClipboardLimits.maxInputPixels) -> Data? {
        guard data.count <= ClipboardLimits.maxImageInputBytes,
              let size = ClipboardStore.pixelSize(of: data), size.width > 0, size.height > 0 else { return nil }
        let pixels = size.width * size.height
        // The header says how big it will be once decoded: refuse the absurd before decoding.
        guard pixels <= rejectPixels, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        var side = max(size.width, size.height)
        if pixels > workingPixels {
            // Decode at a size that costs at most `workingPixels`, never at full size.
            side = max(1, Int(Double(side) * (Double(workingPixels) / Double(pixels)).squareRoot()))
        }
        let budget = limit * 2
        if data.count > budget {
            side = min(side, max(1, Int(Double(max(size.width, size.height))
                * (Double(budget) / Double(data.count)).squareRoot())))
        }
        for attempt in 0..<8 {
            if attempt > 0 && side < 16 { return nil }   // too small to be worth keeping
            guard let png = renderPNG(source, longestSide: side) else { return nil }
            if png.count <= limit { return png }
            side = Int(Double(side) * 0.7)
        }
        return nil
    }

    private static func renderPNG(_ source: CGImageSource, longestSide: Int) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,   // respects the photo's rotation
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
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
