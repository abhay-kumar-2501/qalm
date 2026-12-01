import CoreGraphics
import Foundation
import Vision

// Pass 1 of text from screen (design spec 7.1): as soon as the frame is frozen, a fast text pass
// on a half-resolution copy finds the lines (and, in the same Vision handler, QR codes and
// barcodes) so the overlay can light them. It runs off the main actor, only after the user's
// hotkey or command, and is cancelled when the overlay closes. Nothing is stored or sent.

/// What pass 1 found, in unit coordinates of the frozen frame (origin top-left, 0...1).
public struct OCRAnalysis: Sendable, Equatable {
    public struct Line: Sendable, Equatable {
        public var text: String
        public var unitRect: CGRect
        public init(text: String, unitRect: CGRect) {
            self.text = text
            self.unitRect = unitRect
        }
    }

    public struct Barcode: Sendable, Equatable {
        public var payload: String
        /// Vision's symbology name, e.g. `VNBarcodeSymbologyQR`.
        public var symbology: String
        public var unitRect: CGRect
        public init(payload: String, symbology: String, unitRect: CGRect) {
            self.payload = payload
            self.symbology = symbology
            self.unitRect = unitRect
        }
    }

    public var lines: [Line]
    public var barcodes: [Barcode]

    public init(lines: [Line] = [], barcodes: [Barcode] = []) {
        self.lines = lines
        self.barcodes = barcodes
    }

    /// At most this many boxes are kept and drawn (spec 7.1 budget).
    public static let maxBoxes = 400

    /// Vision's normalised rectangle (origin bottom-left) as a unit rectangle with origin top-left.
    public static func unitRect(fromVision box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }

    /// Keeps barcodes first (they are few and precious), then lines, up to `maxBoxes` in all.
    public func capped(_ limit: Int = OCRAnalysis.maxBoxes) -> OCRAnalysis {
        let codes = Array(barcodes.prefix(limit))
        return OCRAnalysis(lines: Array(lines.prefix(max(0, limit - codes.count))), barcodes: codes)
    }

    /// Half the pixel size, at least 1 × 1: the size pass 1 reads.
    public static func halfSize(of size: CGSize) -> CGSize {
        CGSize(width: max(1, (size.width / 2).rounded(.down)), height: max(1, (size.height / 2).rounded(.down)))
    }
}

/// Runs pass 1. The live one is Vision; tests substitute a fake stream.
@MainActor protocol OCRAnalyzing: AnyObject {
    /// One or more snapshots, then finishes. Dropping or cancelling the consumer cancels the work.
    func analyze(_ image: CGImage) -> AsyncStream<OCRAnalysis>
}

/// `VNRecognizeTextRequest` (`.fast`, no language correction) and `VNDetectBarcodesRequest` in
/// one `VNImageRequestHandler`, on a half-resolution copy, in a detached task.
@MainActor final class VisionOCRAnalyzer: OCRAnalyzing {
    func analyze(_ image: CGImage) -> AsyncStream<OCRAnalysis> {
        AsyncStream { continuation in
            let requests = VisionRequests()
            let task = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled, let half = Self.downsampled(image) else {
                    continuation.finish()
                    return
                }
                let result = requests.perform(on: half)
                if !Task.isCancelled, let result { continuation.yield(result.capped()) }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
                requests.cancel()
            }
        }
    }

    nonisolated static func downsampled(_ image: CGImage) -> CGImage? {
        let size = OCRAnalysis.halfSize(of: CGSize(width: image.width, height: image.height))
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }
}

/// The two requests, kept so `onTermination` can cancel them while Vision is running.
private final class VisionRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var text: VNRecognizeTextRequest?
    private var codes: VNDetectBarcodesRequest?
    private var cancelled = false

    func perform(on image: CGImage) -> OCRAnalysis? {
        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .fast
        text.usesLanguageCorrection = false
        let codes = VNDetectBarcodesRequest()
        lock.lock()
        if cancelled { lock.unlock(); return nil }
        self.text = text
        self.codes = codes
        lock.unlock()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([text, codes]) } catch { return nil }
        let lines: [OCRAnalysis.Line] = (text.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first,
                  !candidate.string.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return OCRAnalysis.Line(text: candidate.string, unitRect: OCRAnalysis.unitRect(fromVision: observation.boundingBox))
        }
        let barcodes: [OCRAnalysis.Barcode] = (codes.results ?? []).compactMap { observation in
            guard let payload = observation.payloadStringValue, !payload.isEmpty else { return nil }
            return OCRAnalysis.Barcode(payload: payload, symbology: observation.symbology.rawValue,
                                       unitRect: OCRAnalysis.unitRect(fromVision: observation.boundingBox))
        }
        return OCRAnalysis(lines: lines, barcodes: barcodes)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let pending = [text as VNRequest?, codes as VNRequest?]
        lock.unlock()
        pending.forEach { $0?.cancel() }
    }
}
