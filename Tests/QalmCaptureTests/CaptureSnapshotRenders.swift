import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmCapture

/// Renders the text-from-screen overlay, its result card and the colour card to PNG files for
/// design review (`QALM_COMMANDBAR_SNAPSHOTS=<dir> scripts/test.sh --filter CaptureSnapshotRenders`).
/// The overlay uses the real drawing code over a synthetic frozen frame (text-like bars and fake
/// line boxes); SwiftUI parts use `ImageRenderer` over a stand-in for glass. Off unless the
/// variable is set; it asserts nothing about pixels.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"] != nil))
struct CaptureSnapshotRenders {
    let canvas = CGSize(width: 900, height: 560)
    let scale: CGFloat = 2

    var dir: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"] ?? ".")
    }

    /// Lines of the synthetic page: text and their boxes in view points.
    var pageLines: [OCRLine] {
        let rows: [(String, CGFloat, CGFloat, CGFloat)] = [
            ("Release notes", 120, 112, 168),
            ("The quick brown fox jumps over the lazy dog", 120, 156, 380),
            ("and keeps running past the old mill.", 120, 178, 318),
            ("Every frame is analysed when it freezes, so", 120, 222, 372),
            ("text is something you can see and pick.", 120, 244, 340),
            ("Sidebar", 600, 156, 70),
            ("Downloads 12", 600, 178, 112),
            ("Shared 3", 600, 200, 76),
        ]
        return rows.enumerated().map { index, row in
            OCRLine(id: index, text: row.0, rect: CGRect(x: row.1, y: row.2, width: row.3, height: index == 0 ? 22 : 15))
        }
    }

    /// A light window with grey bars where the text would be.
    func frozenFrame() -> CGImage {
        let px = CGSize(width: canvas.width * scale, height: canvas.height * scale)
        let ctx = CGContext(data: nil, width: Int(px.width), height: Int(px.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: px.height)
        ctx.scaleBy(x: scale, y: -scale)
        // Desktop.
        ctx.setFillColor(CGColor(red: 0.42, green: 0.52, blue: 0.66, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: canvas))
        // Window.
        let window = CGRect(x: 80, y: 60, width: 740, height: 440)
        ctx.addPath(CGPath(roundedRect: window, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.setFillColor(CGColor(gray: 0.98, alpha: 1))
        ctx.fillPath()
        ctx.setFillColor(CGColor(gray: 0.93, alpha: 1))
        ctx.fill(CGRect(x: 580, y: 60, width: 240, height: 440).intersection(window))
        for (i, color) in [CGColor(red: 1, green: 0.37, blue: 0.34, alpha: 1), CGColor(red: 1, green: 0.74, blue: 0.18, alpha: 1),
                           CGColor(red: 0.16, green: 0.78, blue: 0.25, alpha: 1)].enumerated() {
            ctx.setFillColor(color)
            ctx.fillEllipse(in: CGRect(x: 96 + CGFloat(i) * 20, y: 74, width: 12, height: 12))
        }
        // Text-like bars inside each line box.
        for line in pageLines {
            ctx.setFillColor(CGColor(gray: line.id == 0 ? 0.15 : 0.32, alpha: 1))
            var x = line.rect.minX
            var word = 0
            while x < line.rect.maxX - 4 {
                let w = min(CGFloat([34, 22, 48, 28, 40, 18][word % 6]), line.rect.maxX - x)
                ctx.addPath(CGPath(roundedRect: CGRect(x: x, y: line.rect.minY + 3, width: w, height: line.rect.height - 6),
                                   cornerWidth: 2, cornerHeight: 2, transform: nil))
                ctx.fillPath()
                x += w + 6
                word += 1
            }
        }
        return ctx.makeImage()!
    }

    /// Composites the overlay at `scale` into a bitmap; `extra` draws on top (flipped, points).
    func renderOverlay(selection: CGRect?, selected: Set<Int>, pointer: CGPoint?, loupe: Bool, showsHint: Bool,
                       extra: ((CGContext) -> Void)? = nil) -> NSBitmapImageRep {
        let image = frozenFrame()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width * scale), pixelsHigh: Int(canvas.height * scale),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let graphics = NSGraphicsContext(bitmapImageRep: rep)!
        let ctx = graphics.cgContext
        ctx.translateBy(x: 0, y: canvas.height * scale)
        ctx.scaleBy(x: scale, y: -scale)
        let flipped = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = flipped
        let bounds = CGRect(origin: .zero, size: canvas)
        let lines = pageLines
        OCROverlayDrawing.drawFrame(in: ctx, image: image, bounds: bounds, hole: selection)
        OCROverlayDrawing.drawLit(in: ctx, image: image, lines: lines, bounds: bounds)
        var chrome = OCROverlayDrawing.Chrome()
        chrome.selection = selection
        chrome.selectedLines = lines.filter { selected.contains($0.id) }.map(\.rect)
        chrome.pointer = pointer
        chrome.showsGuides = selection == nil
        chrome.loupe = loupe
        OCROverlayDrawing.drawChrome(in: ctx, state: chrome, image: image, bounds: bounds)
        if showsHint, let hint = renderSwiftUI(OCRHintCapsule(usesGlass: false)) {
            let size = CGSize(width: CGFloat(hint.width) / scale, height: CGFloat(hint.height) / scale)
            draw(hint, in: CGRect(x: (canvas.width - size.width) / 2, y: 24, width: size.width, height: size.height), ctx: ctx)
        }
        extra?(ctx)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    func renderSwiftUI<V: View>(_ view: V) -> CGImage? {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
        renderer.scale = scale
        return renderer.cgImage
    }

    /// Draws a CGImage upright into a flipped context.
    func draw(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    func write(_ rep: NSBitmapImageRep, _ name: String) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent(name))
    }

    @Test func overlayWithLitLinesAndASelection() throws {
        let lines = pageLines
        let selected: Set<Int> = [1, 2]
        let selection = try #require(OCRBlocks.union(of: selected, in: lines))
        let rep = renderOverlay(selection: selection, selected: selected, pointer: CGPoint(x: 342, y: 186),
                                loupe: true, showsHint: true)
        try write(rep, "capture-ocr-overlay.png")
    }

    @Test func overlayWithTheResultCard() throws {
        let lines = pageLines
        let selected: Set<Int> = [1, 2]
        let selection = try #require(OCRBlocks.union(of: selected, in: lines))
        let model = OCRCardModel()
        let text = "The quick brown fox jumps over the lazy dog\nand keeps running."
        model.content = .text(text)
        model.language = "English"
        let card = OCRResultCardView(model: model, usesGlass: false)
        let rendered = try #require(renderSwiftUI(card))
        let size = CGSize(width: CGFloat(rendered.width) / scale, height: CGFloat(rendered.height) / scale)
        let frame = OCRCardText.placement(selection: selection, cardSize: size, bounds: CGRect(origin: .zero, size: canvas))
        let rep = renderOverlay(selection: selection, selected: selected, pointer: nil, loupe: false, showsHint: false) { ctx in
            draw(rendered, in: frame, ctx: ctx)
        }
        try write(rep, "capture-ocr-card.png")
    }

    @Test func colourCard() throws {
        let model = ColorCardModel(recent: ["#559286", "#336699", "#E4572E", "#F3A712", "#29335C", "#A8C686", "#669BBC",
                                            "#FFFFFF", "#1B1B1E", "#D7263D", "#02C39A", "#F0F3BD"],
                                   hex: "#559286", copied: .hex)
        let size = CGSize(width: 340, height: 236)
        let view = ZStack {
            // A flat desktop keeps the PNG small; the card itself is what is reviewed.
            Color(red: 0.42, green: 0.52, blue: 0.66)
            ColorCardView(model: model, copy: { _ in }, usesGlass: false)
                .clipShape(RoundedRectangle(cornerRadius: NativeMetrics.panelCornerRadius, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        }
        .frame(width: size.width, height: size.height)
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        let image = try #require(renderer.cgImage)
        let rep = NSBitmapImageRep(cgImage: image)
        try write(rep, "capture-colour-card.png")
    }
}
