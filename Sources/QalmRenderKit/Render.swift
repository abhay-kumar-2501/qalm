import AppKit
import ImageIO
import QalmCore
import SwiftUI
import UniformTypeIdentifiers

/// One appearance a surface is rendered in. The raw value is the file-name suffix.
public enum Variant: String, CaseIterable, Sendable, Hashable, Codable {
    case dark, light
    /// Increase Contrast, on the dark appearance.
    case increaseContrast = "increase-contrast"
    /// Reduce Transparency, on the dark appearance.
    case reduceTransparency = "reduce-transparency"

    public var isDark: Bool { self != .light }

    var appearance: NSAppearance.Name {
        switch self {
        case .dark, .reduceTransparency: .darkAqua
        case .light: .aqua
        case .increaseContrast: .accessibilityHighContrastDarkAqua
        }
    }

    /// The accessibility flags published to the HUD environment for this variant.
    public var accessibility: HUDAccessibility {
        HUDAccessibility(increaseContrast: self == .increaseContrast, reduceTransparency: self == .reduceTransparency)
    }
}

/// What `Render.png` draws between the backdrop and the view.
public enum RenderFrame: Sendable {
    /// Clear simulated glass in a rounded rectangle (the Lumen frame: the view draws its own scrim
    /// and plates). With Reduce Transparency or Increase Contrast the glass is skipped.
    case glass(cornerRadius: CGFloat)
    /// Today's panels: simulated glass plus the tint `.regular` glass adds, so content built for
    /// today's `GlassBackground` reads as it does on screen. Used by the baseline.
    case todayGlass(cornerRadius: CGFloat)
    /// An opaque standard window (Settings, onboarding, what's new): window background colour.
    case window(cornerRadius: CGFloat)
    /// Nothing: the view is drawn straight on the backdrop (Island, menu bar strips).
    case bare
}

public enum RenderError: Error, CustomStringConvertible {
    case noBitmap(String)
    case encodeFailed(String)
    case blank(String, changed: Int, colours: Int)
    case tooLarge(String, bytes: Int, limit: Int)

    public var description: String {
        switch self {
        case .noBitmap(let f): "no bitmap for \(f)"
        case .encodeFailed(let f): "PNG encoding failed for \(f)"
        case .blank(let f, let n, let c):
            "\(f) looks blank: the view changes \(n) sampled pixels (\(c) colours) over backdrop and frame alone"
        case .tooLarge(let f, let b, let l): "\(f) is \(b / 1000) KB, limit \(l / 1000) KB"
        }
    }
}

/// Offscreen PNG renders of real views (PRD 10). One technique: an offscreen borderless
/// `NSWindow` hosting an `NSHostingView`, laid out, a short run-loop spin, then `cacheDisplay`
/// at 2x, so AppKit-backed controls (sliders, toggles, lists, text fields) draw for real.
///
/// Everything is a no-op unless `QALM_RENDER_DIR` is set; suites gate on `Render.isEnabled` so
/// CI stays fast. Environment, all optional:
///   QALM_RENDER_DIR       output root (render.sh: docs/screenshots/redesign)
///   QALM_RENDER_BASELINE  1: baseline suites write today's surfaces to <root>/baseline
///   QALM_RENDER_ONLY      comma-separated surface ids
///   QALM_RENDER_THEMES    comma-separated theme ids
///   QALM_RENDER_VARIANTS  comma-separated variants (dark, light, increase-contrast, reduce-transparency)
///   QALM_RENDER_MANIFEST  folder where completeness tests write the expected file list
@MainActor public enum Render {
    // MARK: Configuration

    private nonisolated static var env: [String: String] { ProcessInfo.processInfo.environment }

    /// The output root, or nil when renders are off.
    public nonisolated static var outputRoot: URL? {
        guard let path = env["QALM_RENDER_DIR"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// True when render suites should run (`QALM_RENDER_DIR` set).
    public nonisolated static var isEnabled: Bool { outputRoot != nil }

    /// True when baseline suites should run (`QALM_RENDER_DIR` set and `QALM_RENDER_BASELINE=1`).
    public nonisolated static var baselineEnabled: Bool { isEnabled && env["QALM_RENDER_BASELINE"] == "1" }

    nonisolated static func list(_ key: String) -> Set<String>? {
        guard let raw = env[key], !raw.isEmpty else { return nil }
        return Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// False when `QALM_RENDER_ONLY` excludes the surface.
    public nonisolated static func wants(_ id: SurfaceID) -> Bool { list("QALM_RENDER_ONLY")?.contains(id.rawValue) ?? true }

    /// Applies a theme and variant to a view before it is rendered.
    public typealias ThemeInjector = @MainActor (_ theme: String, _ variant: Variant, _ view: AnyView) -> AnyView

    /// The default injector, immutable so no suite can change it for another (suites interleave
    /// on the main actor while a render spins the run loop). P0 has no themes, so it is the
    /// identity; the token phase replaces this constant with one that injects `\.qTheme`.
    /// A suite that needs something else passes `theme:` to `png`.
    public static let defaultTheme: ThemeInjector = { _, _, view in view }

    /// Pixels per point of every render.
    public static let scale: CGFloat = 2
    /// File-size limit per PNG (PRD 10.4).
    public static let maxBytes = 300_000

    // MARK: Rendering

    /// Renders `view` at `size` (points) for each theme and variant, over `backdrop`, and writes
    /// `<root>/<theme>/<id>/<id>-<state>-<variant>.png`. `themes` and `variants` default to the
    /// matrix for the surface and state (`RenderMatrix`, PRD 10.4), filtered by the environment.
    /// The canvas is `size` plus `margin` on every side (backdrop shows in the margin).
    /// Asserts each PNG (PRD 10.5): the view must visibly draw something (see `write`), and the
    /// file must fit `maxBytes`; throws `RenderError` otherwise. Returns the files written.
    @discardableResult
    public static func png<V: View>(_ view: V, id: SurfaceID, state: String, size: CGSize,
                                    themes: [String]? = nil, variants: Set<Variant>? = nil,
                                    backdrop: Backdrop = .dusk, frame: RenderFrame = .glass(cornerRadius: 16),
                                    margin: CGFloat = 24, settle: TimeInterval = 0.2,
                                    minColours: Int = 8, maxBytes: Int = Render.maxBytes,
                                    theme: ThemeInjector = Render.defaultTheme) throws -> [URL] {
        guard let root = outputRoot, wants(id) else { return [] }
        var written: [URL] = []
        for entry in RenderMatrix.entries(id, state: state, themes: themes, variants: variants) {
            let url = root.appendingPathComponent(entry.path)
            let themed = theme(entry.theme, entry.variant, AnyView(view))
            try write(themed, to: url, size: size, variant: entry.variant, backdrop: backdrop, frame: frame,
                      margin: margin, settle: settle, minColours: minColours, maxBytes: maxBytes)
            written.append(url)
        }
        return written
    }

    /// Renders today's surface into `<root>/baseline/<id>/<id>-<state>-<variant>.png` (P0). Only
    /// when `baselineEnabled`; the variant filter applies.
    @discardableResult
    public static func baseline<V: View>(_ view: V, id: SurfaceID, state: String, size: CGSize,
                                         variants: Set<Variant> = [.dark, .light], backdrop: Backdrop = .dusk,
                                         frame: RenderFrame = .todayGlass(cornerRadius: 16), margin: CGFloat = 24,
                                         settle: TimeInterval = 0.2, minColours: Int = 8,
                                         maxBytes: Int = Render.maxBytes) throws -> [URL] {
        guard baselineEnabled, let root = outputRoot, wants(id) else { return [] }
        let filter = list("QALM_RENDER_VARIANTS")
        var written: [URL] = []
        for variant in Variant.allCases where variants.contains(variant) && (filter?.contains(variant.rawValue) ?? true) {
            let url = root.appendingPathComponent(RenderMatrix.path(theme: "baseline", id: id, state: state, variant: variant))
            try write(view, to: url, size: size, variant: variant, backdrop: backdrop, frame: frame, margin: margin,
                      settle: settle, minColours: minColours, maxBytes: maxBytes)
            written.append(url)
        }
        return written
    }

    /// Renders and writes one PNG at an explicit URL (legacy snapshot variables use this too).
    ///
    /// Blank check: the same canvas is also rendered with an empty view in place of `view`
    /// (backdrop and frame alone), and inside the view's rectangle at least 0.2% of sampled
    /// pixels (minimum 10) must differ, in at least `minColours` distinct colours. A view that
    /// draws nothing therefore fails however colourful the backdrop is.
    public static func write<V: View>(_ view: V, to url: URL, size: CGSize, variant: Variant,
                                      backdrop: Backdrop = .dusk, frame: RenderFrame = .glass(cornerRadius: 16),
                                      margin: CGFloat = 24, settle: TimeInterval = 0.2, minColours: Int = 8,
                                      maxBytes: Int = Render.maxBytes) throws {
        let canvas = CGSize(width: size.width + 2 * margin, height: size.height + 2 * margin)
        let composed = compose(view, size: size, canvas: canvas, variant: variant, backdrop: backdrop, frame: frame,
                               margin: margin)
        let name = url.lastPathComponent
        guard let rep = bitmap(composed, size: canvas, variant: variant, settle: settle) else { throw RenderError.noBitmap(name) }
        let empty = compose(EmptyView(), size: size, canvas: canvas, variant: variant, backdrop: backdrop, frame: frame,
                            margin: margin)
        guard let reference = bitmap(empty, size: canvas, variant: variant, settle: 0.05) else { throw RenderError.noBitmap(name) }
        let rect = CGRect(x: margin, y: margin, width: size.width, height: size.height)
        let (samples, changed, colours) = difference(rep, reference, in: rect)
        guard changed >= max(10, samples / 500), colours >= minColours else {
            throw RenderError.blank(name, changed: changed, colours: colours)
        }
        guard let cg = rep.cgImage, let data = opaquePNG(cg) else { throw RenderError.encodeFailed(name) }
        guard data.count <= maxBytes else { throw RenderError.tooLarge(name, bytes: data.count, limit: maxBytes) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// The backdrop, the frame and the view, on a canvas of `canvas` points.
    static func compose<V: View>(_ view: V, size: CGSize, canvas: CGSize, variant: Variant, backdrop: Backdrop,
                                 frame: RenderFrame, margin: CGFloat) -> some View {
        let backdropImage = backdropImage(backdrop, canvas: canvas)
        let opaque = variant == .reduceTransparency || variant == .increaseContrast
        let origin = CGPoint(x: margin, y: margin)
        let view = view.frame(width: size.width, height: size.height)
        return ZStack(alignment: .topLeading) {
            Image(decorative: backdropImage, scale: scale)
                .resizable()
                .frame(width: canvas.width, height: canvas.height)
            Group {
                switch frame {
                case .glass(let radius):
                    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                    if opaque {
                        view.background(Color(nsColor: .windowBackgroundColor), in: shape).clipShape(shape)
                    } else {
                        view.background {
                            GlassShape(blurred: blurredImage(backdrop, canvas: canvas), canvas: canvas, origin: origin,
                                       shape: shape)
                        }
                        .clipShape(shape)
                    }
                case .todayGlass(let radius):
                    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                    let tint = variant.isDark ? Color.black.opacity(0.42) : Color.white.opacity(0.62)
                    if opaque {
                        view.background(Color(nsColor: .windowBackgroundColor), in: shape).clipShape(shape)
                    } else {
                        view.background {
                            GlassShape(blurred: blurredImage(backdrop, canvas: canvas), canvas: canvas, origin: origin,
                                       shape: shape, tint: tint)
                        }
                        .clipShape(shape)
                    }
                case .window(let radius):
                    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                    view.background(Color(nsColor: .windowBackgroundColor), in: shape)
                        .clipShape(shape)
                        .overlay { shape.strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5) }
                case .bare:
                    view
                }
            }
            .frame(width: size.width, height: size.height)
            .shadow(color: .black.opacity(frameHasShadow(frame) ? 0.28 : 0), radius: 14, y: 6)
            .offset(x: origin.x, y: origin.y)
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
        .environment(\.colorScheme, variant.isDark ? .dark : .light)
        .hudRendering(HUDRendering(accessibility: variant.accessibility))
    }

    private static func frameHasShadow(_ frame: RenderFrame) -> Bool {
        if case .bare = frame { return false }
        return true
    }

    private struct ImageKey: Hashable { let backdrop: Backdrop; let w: Int; let h: Int; let blurred: Bool }
    private static var images: [ImageKey: CGImage] = [:]

    static func backdropImage(_ backdrop: Backdrop, canvas: CGSize) -> CGImage {
        let key = ImageKey(backdrop: backdrop, w: Int(canvas.width * scale), h: Int(canvas.height * scale), blurred: false)
        if let cached = images[key] { return cached }
        if images.count > 32 { images.removeAll() }
        let image = backdrop.image(pixels: CGSize(width: key.w, height: key.h))
        images[key] = image
        return image
    }

    static func blurredImage(_ backdrop: Backdrop, canvas: CGSize) -> CGImage {
        let key = ImageKey(backdrop: backdrop, w: Int(canvas.width * scale), h: Int(canvas.height * scale), blurred: true)
        if let cached = images[key] { return cached }
        let source = backdropImage(backdrop, canvas: canvas)
        if images.count > 32 { images.removeAll() }
        let image = SimulatedGlass.blurred(source, scale: scale)
        images[key] = image
        return image
    }

    /// The core technique: draws `view` through an offscreen `NSHostingView` at `size` points and
    /// `Render.scale`. The window is never ordered on screen and never becomes key.
    public static func bitmap<V: View>(_ view: V, size: CGSize, variant: Variant,
                                       settle: TimeInterval = 0.2) -> NSBitmapImageRep? {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: variant.appearance)
        host.appearance = NSAppearance(named: variant.appearance)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))
        host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                         pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// The size a view asks for (`NSHostingView.fittingSize`), rounded up to whole points: for
    /// surfaces whose height follows their content.
    public static func fittingSize<V: View>(_ view: V, variant: Variant = .light) -> CGSize {
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: variant.appearance)
        let size = host.fittingSize
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    /// Compares two renders of the same canvas inside `rect` (points, top-left origin) on a sparse
    /// grid: the number of samples, how many differ by more than 6/255 in any channel, and the
    /// distinct colours among those that differ.
    static func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, in rect: CGRect) -> (samples: Int, changed: Int, colours: Int) {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return (1, 0, 0) }
        let px = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
            .intersection(CGRect(x: 0, y: 0, width: a.pixelsWide, height: a.pixelsHigh))
        let step = max(2, Int(min(px.width, px.height)) / 200)
        var samples = 0, changed = 0
        var seen = Set<UInt32>()
        var p = [Int](repeating: 0, count: 4), q = [Int](repeating: 0, count: 4)
        for y in stride(from: Int(px.minY), to: Int(px.maxY), by: step) {
            for x in stride(from: Int(px.minX), to: Int(px.maxX), by: step) {
                samples += 1
                a.getPixel(&p, atX: x, y: y)
                b.getPixel(&q, atX: x, y: y)
                if abs(p[0] - q[0]) > 6 || abs(p[1] - q[1]) > 6 || abs(p[2] - q[2]) > 6 {
                    changed += 1
                    seen.insert(UInt32(p[0]) << 16 | UInt32(p[1]) << 8 | UInt32(p[2]))
                }
            }
        }
        return (samples, changed, seen.count)
    }

    /// Distinct colours on a sparse grid: a blank or failed render has very few.
    public static func distinctColours(_ rep: NSBitmapImageRep) -> Int {
        var seen = Set<UInt32>()
        let step = max(2, min(rep.pixelsWide, rep.pixelsHigh) / 200)
        for y in stride(from: 0, to: rep.pixelsHigh, by: step) {
            for x in stride(from: 0, to: rep.pixelsWide, by: step) {
                guard let c = rep.colorAt(x: x, y: y) else { continue }
                let r = UInt32((c.redComponent * 255).rounded()), g = UInt32((c.greenComponent * 255).rounded())
                let b = UInt32((c.blueComponent * 255).rounded())
                seen.insert(r << 16 | g << 8 | b)
            }
        }
        return seen.count
    }

    /// PNG without an alpha channel (every render is opaque), which keeps files small.
    public static func opaquePNG(_ image: CGImage) -> Data? {
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let opaque = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, opaque, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
