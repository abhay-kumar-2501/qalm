import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// One window screenshot (10A.3 `window_screenshot`).
public struct WindowImage: Sendable, Equatable {
    public var jpeg: Data
    /// Pixel size of the JPEG.
    public var pixelSize: CGSize
    /// The window's frame in global screen points, top-left origin (the AX space).
    public var windowFrame: CGRect
    public var windowTitle: String?

    public init(jpeg: Data, pixelSize: CGSize, windowFrame: CGRect, windowTitle: String?) {
        self.jpeg = jpeg
        self.pixelSize = pixelSize
        self.windowFrame = windowFrame
        self.windowTitle = windowTitle
    }

    /// Maps a point in image pixels to global screen points.
    public func screenPoint(forPixel p: CGPoint) -> CGPoint {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return windowFrame.origin }
        return CGPoint(x: windowFrame.minX + p.x * windowFrame.width / pixelSize.width,
                       y: windowFrame.minY + p.y * windowFrame.height / pixelSize.height)
    }
}

public enum WindowCaptureError: Error, Sendable, Equatable {
    case notPermitted
    case noWindow(String)
    case failed(String)

    public var message: String {
        switch self {
        case .notPermitted: "qalm does not have Screen Recording permission."
        case .noWindow(let app): "\(app) has no capturable window (minimised windows cannot be captured)."
        case .failed(let why): "The screenshot failed: \(why)"
        }
    }
}

/// The tier 3 capture driver: one window only, never the display.
public protocol WindowCapturing: Sendable {
    /// `highlight`, in global screen points, is outlined in the image (the confirmation crop).
    func capture(app: String, window: String?, highlight: CGRect?) async throws -> WindowImage
}

/// ScreenCaptureKit window capture (`SCScreenshotManager` with a single-window filter). Works for
/// covered and background windows, not minimised ones (open point 18 covers other Spaces).
public struct LiveWindowCapture: WindowCapturing {
    /// 10A.3: 1,568 px on the long edge at most.
    public static let maxLongEdge: CGFloat = 1_568
    public static let jpegQuality: CGFloat = 0.8

    public init() {}

    public func capture(app: String, window: String?, highlight: CGRect?) async throws -> WindowImage {
        guard CGPreflightScreenCaptureAccess() else { throw WindowCaptureError.notPermitted }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw WindowCaptureError.failed(error.localizedDescription)
        }
        let candidates = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == app && $0.windowLayer == 0 && $0.frame.width > 1 && $0.frame.height > 1
                && $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
        }
        let match: SCWindow? = if let window, !window.isEmpty {
            candidates.first { ($0.title ?? "").localizedCaseInsensitiveContains(window) }
        } else {
            candidates.first(where: \.isOnScreen) ?? candidates.first
        }
        guard let scWindow = match else { throw WindowCaptureError.noWindow(app) }
        let frame = scWindow.frame
        let title = scWindow.title
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        let pixels = CGSize(width: frame.width * scale, height: frame.height * scale)
        let fit = min(1, Self.maxLongEdge / max(pixels.width, pixels.height))
        config.width = max(1, Int((pixels.width * fit).rounded()))
        config.height = max(1, Int((pixels.height * fit).rounded()))
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let image: CGImage
        do {
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw WindowCaptureError.failed(error.localizedDescription)
        }
        let size = CGSize(width: image.width, height: image.height)
        var outline: CGRect?
        if let highlight {
            // Global points to image pixels; CG's origin is bottom-left.
            let sx = size.width / frame.width, sy = size.height / frame.height
            outline = CGRect(x: (highlight.minX - frame.minX) * sx,
                             y: size.height - (highlight.maxY - frame.minY) * sy,
                             width: highlight.width * sx, height: highlight.height * sy)
        }
        guard let jpeg = Self.jpeg(image, outline: outline) else { throw WindowCaptureError.failed("JPEG encoding failed") }
        return WindowImage(jpeg: jpeg, pixelSize: size, windowFrame: frame, windowTitle: title)
    }

    static func jpeg(_ image: CGImage, outline: CGRect?) -> Data? {
        var source = image
        if let outline,
           let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            ctx.setStrokeColor(CGColor(red: 1, green: 0.69, blue: 0, alpha: 1))
            ctx.setLineWidth(4)
            ctx.stroke(outline.insetBy(dx: -4, dy: -4))
            if let outlined = ctx.makeImage() { source = outlined }
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, source, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
