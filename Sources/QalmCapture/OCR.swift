import AppKit
import CoreGraphics
import Foundation
import QalmCore
@preconcurrency import ScreenCaptureKit
import Vision

// Text from screen (spec 10.4): the display under the pointer is captured with ScreenCaptureKit
// (user-initiated, Screen Recording needed), frozen in qalm's own full-screen window, the user
// drags a rectangle with events in that window (no global monitor), Vision reads the crop, and
// the text goes to the pasteboard. The image lives in memory only until the crop has been read:
// it is never stored and never sent anywhere.

// MARK: Pure geometry and text

public enum OCRGeometry {
    /// Smallest drag that counts as a selection, in points.
    public static let minimumSide: CGFloat = 8

    /// The rectangle spanned by two drag points, in view coordinates.
    public static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// Maps a selection in a top-left-origin view of `viewSize` points onto the captured image of
    /// `imageSize` pixels (also top-left origin), clamped to the image. Nil when empty or too small.
    public static func cropRect(selection: CGRect, viewSize: CGSize, imageSize: CGSize) -> CGRect? {
        guard viewSize.width > 0, viewSize.height > 0, selection.width >= minimumSide, selection.height >= minimumSide else { return nil }
        let sx = imageSize.width / viewSize.width, sy = imageSize.height / viewSize.height
        let scaled = CGRect(x: selection.minX * sx, y: selection.minY * sy, width: selection.width * sx, height: selection.height * sy)
        let clamped = scaled.intersection(CGRect(origin: .zero, size: imageSize)).integral
        guard !clamped.isNull, clamped.width >= 2, clamped.height >= 2 else { return nil }
        return clamped.intersection(CGRect(origin: .zero, size: imageSize))
    }
}

public enum OCRText {
    public struct Line: Sendable, Equatable {
        public var text: String
        /// Vision's normalised box: origin bottom-left, 0...1.
        public var box: CGRect
        public init(text: String, box: CGRect) {
            self.text = text
            self.box = box
        }
    }

    /// Reading order: top to bottom, left to right, with boxes whose vertical centres are within
    /// half a line of each other treated as one row (joined by a space). Rows are joined by newlines.
    public static func join(_ lines: [Line]) -> String {
        let cleaned = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        let sorted = cleaned.sorted { $0.box.midY != $1.box.midY ? $0.box.midY > $1.box.midY : $0.box.minX < $1.box.minX }
        var rows: [[Line]] = []
        for line in sorted {
            if let last = rows.last?.first, abs(last.box.midY - line.box.midY) < max(last.box.height, line.box.height) * 0.5 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        return rows.map { row in row.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ") }
            .joined(separator: "\n")
    }

    /// `OCR 214 ch`, the title of the result activity.
    public static func activityTitle(characters: Int) -> String { "OCR \(characters) ch" }

    /// Line breaks (and the spaces around them) joined into single spaces.
    public static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// `addition` after `existing` (the current clipboard text), on a new line when both have text.
    public static func appending(_ addition: String, to existing: String?) -> String {
        guard let existing, !existing.isEmpty else { return addition }
        return existing.hasSuffix("\n") ? existing + addition : existing + "\n" + addition
    }
}

/// Settings of text from screen (spec 10).
public enum OCRSettings {
    /// Release the mouse, copy, close: no card (the behaviour before the card).
    public static let instant = SettingKey<Bool>("capture.ocr.instant", default: false)
    /// The card copies with line breaks; L toggles it.
    public static let keepLineBreaks = SettingKey<Bool>("capture.ocr.keepLineBreaks", default: true)
}

/// What the user chose in the overlay (spec 7.2).
struct OCRSelection: Equatable {
    enum Output: Equatable {
        /// Replace the clipboard with the text.
        case text
        /// Copy the cropped region as a PNG.
        case image
        /// Append the text to the current clipboard text.
        case append
    }

    /// In view points, origin top-left.
    var region: CGRect
    var viewSize: CGSize
    /// False joins the lines with spaces.
    var lineBreaks: Bool
    var output: Output
    /// The text the card already read (pass 2, or a barcode payload); nil to read it now.
    var text: String?

    init(region: CGRect, viewSize: CGSize, lineBreaks: Bool = true, output: Output = .text, text: String? = nil) {
        self.region = region
        self.viewSize = viewSize
        self.lineBreaks = lineBreaks
        self.output = output
        self.text = text
    }
}

// MARK: Seams

/// Reads text from an image. The live one is Vision; tests substitute a fake.
@MainActor protocol TextRecognizing: AnyObject {
    func recognize(_ image: CGImage) async -> [OCRText.Line]
}

/// `VNRecognizeTextRequest`, accurate, with the language detected automatically.
@MainActor final class VisionTextRecognizer: TextRecognizing {
    func recognize(_ image: CGImage) async -> [OCRText.Line] {
        await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do { try handler.perform([request]) } catch { return [OCRText.Line]() }
            return (request.results ?? []).compactMap { observation in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                return OCRText.Line(text: candidate.string, box: observation.boundingBox)
            }
        }.value
    }
}

struct CapturedScreen {
    var image: CGImage
    /// The display the image came from; nil only in tests without a screen.
    var screen: NSScreen?
}

/// Grabs the display under the pointer. The live one is ScreenCaptureKit.
@MainActor protocol ScreenGrabbing: AnyObject {
    func captureDisplayUnderPointer() async -> CapturedScreen?
}

@MainActor final class ScreenCaptureKitGrabber: ScreenGrabbing {
    func captureDisplayUnderPointer() async -> CapturedScreen? {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else { return nil }
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let own = content.applications.filter { $0.processID == ownPID }
            let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            let config = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            config.width = Int(screen.frame.width * scale)
            config.height = Int(screen.frame.height * scale)
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return CapturedScreen(image: image, screen: screen)
        } catch {
            return nil
        }
    }
}

/// Lets the user pick text over the frozen frame. `analysis` delivers pass 1 so detected lines
/// can be lit as they arrive; the selector stops consuming it (which cancels pass 1) when it
/// returns. Nil when cancelled: the pasteboard is then left alone.
@MainActor protocol RegionSelecting: AnyObject {
    func select(in captured: CapturedScreen, analysis: AsyncStream<OCRAnalysis>) async -> OCRSelection?
    func cancel()
}

// MARK: The flow

/// Capture, analyse, select, recognise, copy. One run at a time.
@MainActor final class OCRService {
    enum Result: Equatable {
        case copied(characters: Int)
        case copiedImage
        case noText
        case cancelled
        case notPermitted
        case failed(String)
    }

    private let context: AppContext
    private let grabber: any ScreenGrabbing
    private let selector: any RegionSelecting
    private let recognizer: any TextRecognizing
    private let analyzer: any OCRAnalyzing
    private let pasteboard: NSPasteboard
    private(set) var isRunning = false

    init(context: AppContext, grabber: any ScreenGrabbing, selector: any RegionSelecting,
         recognizer: any TextRecognizing = VisionTextRecognizer(), analyzer: any OCRAnalyzing = VisionOCRAnalyzer(),
         pasteboard: NSPasteboard = .general) {
        self.context = context
        self.grabber = grabber
        self.selector = selector
        self.recognizer = recognizer
        self.analyzer = analyzer
        self.pasteboard = pasteboard
    }

    @discardableResult
    func run() async -> Result {
        guard !isRunning else { return .cancelled }
        isRunning = true
        defer { isRunning = false }

        guard context.permissions.status(.screenRecording) == .granted else {
            notifyNotPermitted()
            return .notPermitted
        }
        guard let captured = await grabber.captureDisplayUnderPointer() else {
            let message = "The screen could not be captured."
            context.notices.show(Notice(id: "capture.ocr.failed", title: "Text from screen", message: message))
            return .failed(message)
        }
        // Pass 1 starts at once; the selector cancels it by dropping the stream when it returns.
        let analysis = analyzer.analyze(captured.image)
        guard let chosen = await selector.select(in: captured, analysis: analysis) else { return .cancelled }
        let imageSize = CGSize(width: captured.image.width, height: captured.image.height)
        guard let crop = OCRGeometry.cropRect(selection: chosen.region, viewSize: chosen.viewSize, imageSize: imageSize),
              let cropped = captured.image.cropping(to: crop) else { return .cancelled }

        if chosen.output == .image { return copyImage(cropped) }

        var text: String
        if let read = chosen.text {
            text = read
        } else {
            text = OCRText.join(await recognizer.recognize(cropped))
        }
        if !chosen.lineBreaks { text = OCRText.oneLine(text) }
        guard !text.isEmpty else {
            post(title: "No text found", symbol: "text.viewfinder", readout: "none", subtitle: "The clipboard is unchanged")
            return .noText
        }
        let written = chosen.output == .append ? OCRText.appending(text, to: pasteboard.string(forType: .string)) : text
        pasteboard.clearContents()
        pasteboard.setString(written, forType: .string)
        context.pasteboardGuard.markOwnWrite(changeCount: pasteboard.changeCount)
        let count = text.count
        post(title: OCRText.activityTitle(characters: count), symbol: "text.viewfinder", readout: "\(count) ch",
             subtitle: chosen.output == .append ? "Added to the clipboard" : "Copied to the clipboard")
        return .copied(characters: count)
    }

    func cancel() { selector.cancel() }

    /// The crop as a PNG (it is in memory anyway); marked as qalm's own write.
    private func copyImage(_ image: CGImage) -> Result {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            return .failed("The image could not be copied.")
        }
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        context.pasteboardGuard.markOwnWrite(changeCount: pasteboard.changeCount)
        post(title: "OCR image \(image.width) × \(image.height)", symbol: "photo", readout: "PNG",
             subtitle: "Copied to the clipboard")
        return .copiedImage
    }

    private func post(title: String, symbol: String, readout: String, subtitle: String) {
        context.activities.post(Activity(
            id: "capture.ocr", kind: .capture, lifetime: .transient(seconds: 3),
            glyph: ActivityGlyph(symbol: symbol, tint: .accent), readout: .text(readout),
            title: title, subtitle: subtitle))
    }

    private func notifyNotPermitted() {
        let permissions = context.permissions
        context.notices.show(Notice(
            id: "capture.ocr.permission", title: "Text from screen needs Screen Recording",
            message: "Allow qalm under Privacy & Security > Screen Recording, then try again. Nothing was captured.",
            symbol: "record.circle",
            actions: [Notice.Action(id: "open", title: "Open System Settings", role: .primary) {
                permissions.openSystemSettings(for: .screenRecording)
            }, Notice.Action(id: "dismiss", title: "Not now", role: .cancel)]))
    }
}
