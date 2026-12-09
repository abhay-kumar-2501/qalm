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

    /// Where the hint's top edge sits in the flipped overlay view: below the notch or camera
    /// housing (`topInset`), never under it.
    public static func hintTop(topInset: CGFloat) -> CGFloat { max(topInset, 0) + 32 }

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

    /// `Text copied, 214 characters`, the title of the result activity.
    public static func activityTitle(characters: Int) -> String {
        "Text copied, \(characters) \(characters == 1 ? "character" : "characters")"
    }
}

// MARK: Reporting

/// Where the result of a capture goes: a short activity on the Island when it is on, otherwise a
/// small notice (the Island has no observer, so an activity would be dropped and nothing would
/// tell the user what happened). Same test as `NoticeCenter`'s.
@MainActor enum CaptureReport {
    static let noticeSeconds: Double = 4

    static func islandIsListening(_ context: AppContext) -> Bool {
        ((context.activities as? ActivityCenter)?.observerCount ?? 0) > 0
    }

    static func post(_ context: AppContext, id: String, title: String,
                     message: String, symbol: String, readout: String) {
        if islandIsListening(context) {
            context.activities.post(Activity(
                id: id, kind: .capture, lifetime: .transient(seconds: noticeSeconds),
                glyph: ActivityGlyph(symbol: symbol, tint: .accent), readout: .text(readout),
                title: title, subtitle: message))
        } else {
            let notices = context.notices
            // Each result gets its own notice id, so the timer of an earlier result never
            // dismisses a later one early. The previous result's notice is replaced.
            let slot = "\(ObjectIdentifier(notices))|\(id)"
            if let previous = shown[slot] { notices.dismiss(id: previous) }
            let unique = "\(id).\(UUID().uuidString)"
            shown[slot] = unique
            notices.show(Notice(id: unique, title: title, message: message, symbol: symbol))
            // A result is not worth keeping on screen: one timer, no polling.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(noticeSeconds))
                notices.dismiss(id: unique)
                if shown[slot] == unique { shown[slot] = nil }
            }
        }
    }

    /// The notice id currently on screen for each kind of result, per notice presenter.
    private static var shown: [String: String] = [:]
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

/// Lets the user drag a rectangle over the frozen frame. Returns the selection in view points
/// (top-left origin) with the view's size, or nil when cancelled.
@MainActor protocol RegionSelecting: AnyObject {
    func select(in captured: CapturedScreen) async -> (selection: CGRect, viewSize: CGSize)?
    func cancel()
}

// MARK: The flow

/// Capture, select, recognise, copy. One run at a time.
@MainActor final class OCRService {
    enum Result: Equatable {
        case copied(characters: Int)
        case noText
        case cancelled
        case notPermitted
        case failed(String)
    }

    private let context: AppContext
    private let grabber: any ScreenGrabbing
    private let selector: any RegionSelecting
    private let recognizer: any TextRecognizing
    private let pasteboard: NSPasteboard
    private(set) var isRunning = false

    init(context: AppContext, grabber: any ScreenGrabbing, selector: any RegionSelecting,
         recognizer: any TextRecognizing = VisionTextRecognizer(), pasteboard: NSPasteboard = .general) {
        self.context = context
        self.grabber = grabber
        self.selector = selector
        self.recognizer = recognizer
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
        guard let chosen = await selector.select(in: captured) else { return .cancelled }
        let imageSize = CGSize(width: captured.image.width, height: captured.image.height)
        guard let crop = OCRGeometry.cropRect(selection: chosen.selection, viewSize: chosen.viewSize, imageSize: imageSize),
              let cropped = captured.image.cropping(to: crop) else { return .cancelled }

        let lines = await recognizer.recognize(cropped)
        let text = OCRText.join(lines)
        guard !text.isEmpty else {
            post(title: "No text found", message: "Nothing was copied.", symbol: "text.viewfinder", readout: "none")
            return .noText
        }
        context.pasteboardGuard.markOwnWrite(changeCount: LocalPasteboard.write(string: text, to: pasteboard, options: .userCopy))
        let count = text.count
        post(title: OCRText.activityTitle(characters: count), message: "Copied to the clipboard.",
             symbol: "text.viewfinder", readout: "\(count)")
        return .copied(characters: count)
    }

    func cancel() { selector.cancel() }

    private func post(title: String, message: String, symbol: String, readout: String) {
        CaptureReport.post(context, id: "capture.ocr", title: title, message: message, symbol: symbol, readout: readout)
    }

    private func notifyNotPermitted() {
        let permissions = context.permissions
        context.notices.show(Notice(
            id: "capture.ocr.permission", title: "Text from screen needs Screen Recording",
            message: "Allow Screen Recording for qalm in System Settings, then try again. Nothing was captured.",
            symbol: "record.circle",
            // `request` asks macOS first, which adds qalm to the Screen Recording list, and opens
            // System Settings when no prompt can be shown. Opening the pane alone shows a list
            // that does not contain qalm yet.
            actions: [Notice.Action(id: "open", title: "Allow Screen Recording", role: .primary) {
                permissions.request(.screenRecording)
            }, Notice.Action(id: "dismiss", title: "Not now", role: .cancel)]))
    }
}
