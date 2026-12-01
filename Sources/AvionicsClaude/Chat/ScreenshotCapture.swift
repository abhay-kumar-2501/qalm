import AppKit
import CoreGraphics
import ImageIO
import AvionicsCore
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

/// Screenshot context for a chat message: the display under the mouse, Avionics' own windows
/// excluded, at most 2,000 px on the long edge, JPEG quality 0.8. Only called when the user has
/// turned the per-message toggle on; never automatic.
@MainActor enum ScreenshotCapture {
    nonisolated static let maxLongEdge: CGFloat = 2000

    enum Failure: Error, Equatable {
        case notPermitted
        case noDisplay
        case captureFailed
        var message: String {
            switch self {
            case .notPermitted: return "Screen Recording permission is required for screenshots."
            case .noDisplay: return "No display was found under the mouse."
            case .captureFailed: return "The screenshot could not be taken."
            }
        }
    }

    /// Pixel size scaled so the long edge is at most `maxLongEdge`.
    nonisolated static func scaledSize(width: CGFloat, height: CGFloat, maxLongEdge: CGFloat = maxLongEdge) -> CGSize {
        let long = max(width, height)
        guard long > maxLongEdge, long > 0 else { return CGSize(width: width.rounded(), height: height.rounded()) }
        let factor = maxLongEdge / long
        return CGSize(width: (width * factor).rounded(), height: (height * factor).rounded())
    }

    /// Returns an Anthropic `image` content block (base64 JPEG).
    static func captureImageBlock(permissions: any PermissionChecking) async -> Result<JSON, Failure> {
        guard permissions.status(.screenRecording) == .granted else { return .failure(.notPermitted) }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            return .failure(.noDisplay)
        }
        let scale = screen.backingScaleFactor
        let pixelSize = scaledSize(width: screen.frame.width * scale, height: screen.frame.height * scale)
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else { return .failure(.noDisplay) }
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let own = content.applications.filter { $0.processID == ownPID }
            let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.width = Int(pixelSize.width)
            config.height = Int(pixelSize.height)
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard let jpeg = jpegData(image) else { return .failure(.captureFailed) }
            return .success([
                "type": "image",
                "source": ["type": "base64", "media_type": "image/jpeg", "data": .string(jpeg.base64EncodedString())],
            ])
        } catch {
            return .failure(.captureFailed)
        }
    }

    nonisolated static func jpegData(_ image: CGImage, quality: Double = 0.8) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
