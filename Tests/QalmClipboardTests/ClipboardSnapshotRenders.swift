import AppKit
import Foundation
import QalmCore
import QalmRenderKit
import SwiftUI
import Testing
@testable import QalmClipboard

/// Renders the real history panel over a glass-like backdrop to PNG files for design review
/// (`QALM_COMMANDBAR_SNAPSHOTS=<dir> scripts/test.sh --filter ClipboardSnapshotRenders`).
/// Off unless the variable is set; it asserts nothing about pixels. Fake history only.
/// `scripts/render.sh --baseline` also runs it, writing `baseline/clipboard/clipboard-<name>-<variant>.png`
/// through the render kit (offscreen `NSHostingView`, so the real list draws).
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"] != nil
                           || Render.baselineEnabled))
struct ClipboardSnapshotRenders {
    typealias F = TimelineFixture

    static let code = """
    func snap(_ action: SnapAction, window: AXWindow) throws {
        guard let screen = NSScreen.main else { return }
        let frame = action.frame(in: screen.visibleFrame)
        // One AX round trip, then the ghost.
        try window.setFrame(frame)
        ghost.show(frame, on: screen)
    }
    """

    static let prose = """
    Hi Sam, the quarterly review moved to Thursday at 10:00 in the Baker Street room. Please bring the \
    updated forecast and the notes from last week's planning session; we will go through the open items \
    first and then the hiring plan.

    If Thursday does not work for you, let me know before Wednesday noon and I will find another slot.
    """

    struct Fixture {
        let directory: URL
        let store: ClipboardStore
        var ids: [String: UUID] = [:]
    }

    static func syntheticPNG() -> Data {
        let width = 1440, height = 900
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colors = [CGColor(red: 0.20, green: 0.42, blue: 0.75, alpha: 1), CGColor(red: 0.55, green: 0.35, blue: 0.70, alpha: 1)]
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors as CFArray, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
        context.fill(CGRect(x: 120, y: 120, width: 760, height: 520))
        context.setFillColor(CGColor(red: 0.95, green: 0.65, blue: 0.25, alpha: 1))
        context.fillEllipse(in: CGRect(x: 980, y: 300, width: 320, height: 320))
        context.setFillColor(CGColor(red: 0.2, green: 0.2, blue: 0.25, alpha: 0.7))
        for row in 0..<6 { context.fill(CGRect(x: 170, y: 540 - row * 70, width: 600 - row * 60, height: 26)) }
        let image = context.makeImage()!
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .png, properties: [:])!
    }

    static func makeFixture() -> Fixture {
        let directory = makeTempDirectory()
        let store = ClipboardStore(directory: directory)
        store.load()
        var fixture = Fixture(directory: directory, store: store)
        func add(_ key: String, _ content: CapturedContent, _ app: String, _ date: Date) {
            fixture.ids[key] = store.add(content, source: SourceApp(bundleID: nil, name: app), now: date)?.id
        }
        let files = [URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"),
                     URL(fileURLWithPath: "/System/Library/Fonts/Helvetica.ttc"),
                     URL(fileURLWithPath: "/Users/sam/Desktop/Old report.pdf")]
        add("address", text("Team address · 221B Baker Street, London NW1 6XE"), "Notes", F.date(2026, 10, 2, 9))
        add("files", CapturedContent(kind: .files, data: Data(files.map(\.absoluteString).joined(separator: "\n").utf8),
                                     plain: nil, preview: files.map(\.lastPathComponent).joined(separator: ", "),
                                     detail: "3 files"), "Finder", F.date(2026, 11, 30, 18, 30))
        add("number", text("1,234,567.89"), "Numbers", F.date(2026, 11, 30, 16, 5))
        add("prose", text(prose), "Mail", F.date(2026, 12, 1, 9, 41))
        add("link", text("https://developer.apple.com/documentation/appkit/nspanel?language=swift&platform=macos#overview"),
            "Safari", F.date(2026, 12, 1, 11, 20))
        add("code", text(code), "Xcode", F.date(2026, 12, 1, 13, 41))
        add("colour", text("#559286"), "Figma", F.date(2026, 12, 1, 13, 58))
        add("image", CapturedContent(kind: .image, data: syntheticPNG(), plain: nil, preview: "Image", detail: "1440×900"),
            "Screenshot", F.date(2026, 12, 1, 14, 2))
        if let address = fixture.ids["address"] { store.setPinned(id: address, true) }
        if let code = fixture.ids["code"] {
            store.touch(id: code, now: F.date(2026, 12, 1, 13, 41))
            store.touch(id: code, now: F.date(2026, 12, 1, 13, 41))
        }
        return fixture
    }

    func render(_ name: String, select key: String, configure: (ClipboardPanelModel) -> Void = { _ in }) throws {
        let legacyDir = ProcessInfo.processInfo.environment["QALM_COMMANDBAR_SNAPSHOTS"].map { URL(fileURLWithPath: $0) }
        let fixture = Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let model = ClipboardPanelModel(store: fixture.store, now: { F.now }, calendar: F.calendar)
        model.selectedID = fixture.ids[key]
        model.loadDetailSynchronously()
        for item in fixture.store.items where item.kind == .image {
            if let thumb = ClipboardDetailLoader.thumbnail(at: fixture.store.blobURL(for: item), maxPixels: 64) {
                model.setThumbnail(thumb, for: item.id)
            }
        }
        configure(model)
        let size = ClipboardPanelView.defaultSize
        try Render.baseline(ClipboardPanelView(model: model), id: .clipboard, state: name, size: size,
                            frame: .todayGlass(cornerRadius: NativeMetrics.panelCornerRadius), maxBytes: 1_000_000)
        guard let dir = legacyDir else { model.tearDown(); return }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let view = ZStack {
            // A flat desktop colour (a gradient's dithering doubles the PNG size).
            Color(red: 0.55, green: 0.60, blue: 0.70)
            ClipboardPanelView(model: model)
                .frame(width: size.width, height: size.height)
                .background(RoundedRectangle(cornerRadius: NativeMetrics.panelCornerRadius, style: .continuous)
                    .fill(Color(white: 0.975).opacity(0.94)))
                .clipShape(RoundedRectangle(cornerRadius: NativeMetrics.panelCornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: NativeMetrics.panelCornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.6), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        }
        .frame(width: size.width + 48, height: size.height + 48)
        .environment(\.clipboardOffscreen, true)
        .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        // Opaque 8-bit RGB keeps an 908 × 588 render well under 300 KB.
        guard let image = renderer.cgImage,
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            Issue.record("render failed: \(name)")
            return
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let flat = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: flat).representation(using: .png, properties: [:]) else {
            Issue.record("encode failed: \(name)")
            return
        }
        try png.write(to: dir.appendingPathComponent("clipboard-\(name).png"))
        model.tearDown()
    }

    @Test func renderEveryPreview() throws {
        try render("text", select: "prose")
        try render("code", select: "code")
        try render("colour", select: "colour")
        try render("link", select: "link")
        try render("image", select: "image")
        try render("files", select: "files")
        try render("edit", select: "prose") { model in
            model.handle(.edit)
            model.editText = "Hi Sam, the quarterly review moved to Friday at 11:00 in the Baker Street room."
        }
    }
}
