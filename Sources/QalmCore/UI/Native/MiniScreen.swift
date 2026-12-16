import AppKit
import SwiftUI

/// A miniature of one display (design spec 4.1): wallpaper, menu bar, notch, Dock strip, windows
/// and a placement ghost. A value type built from public, permission-free data (screen frames,
/// the desktop picture URL, CG window bounds); never from screen pixels.
///
/// All rects are in the unit space of the display's full frame with a top-left origin.
public struct MiniScreenSpec: Sendable, Equatable {
    public struct Window: Sendable, Equatable {
        public enum Emphasis: Sendable, Equatable { case normal, target, dimmed }
        public var frame: CGRect
        /// App bundle path, drawn through `IconCache`.
        public var iconPath: String?
        public var emphasis: Emphasis

        public init(frame: CGRect, iconPath: String? = nil, emphasis: Emphasis = .normal) {
            self.frame = frame
            self.iconPath = iconPath
            self.emphasis = emphasis
        }
    }

    /// Frame width / height.
    public var aspect: CGFloat
    /// Unit rect of the visible frame: the gap above is the menu bar, the inset side the Dock.
    public var visible: CGRect
    /// Unit rect of the camera housing, if any.
    public var notch: CGRect?
    /// `NSWorkspace.desktopImageURL(for:)`; nil or undecodable draws the accent gradient.
    public var wallpaperPath: String?
    /// Back to front.
    public var windows: [Window]
    /// Unit rect of the placement being previewed.
    public var ghost: CGRect?
    /// Black overlay opacity (dimming preview): dim percent × 0.0085.
    public var dim: Double
    /// Display name, for VoiceOver.
    public var name: String?

    public init(aspect: CGFloat, visible: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), notch: CGRect? = nil,
                wallpaperPath: String? = nil, windows: [Window] = [], ghost: CGRect? = nil, dim: Double = 0,
                name: String? = nil) {
        self.aspect = aspect
        self.visible = visible
        self.notch = notch
        self.wallpaperPath = wallpaperPath
        self.windows = windows
        self.ghost = ghost
        self.dim = dim
        self.name = name
    }

    /// A 16:10 display with a 3% menu bar and no Dock: the look before any screen is known.
    public static let placeholder = MiniScreenSpec(aspect: 1.6, visible: CGRect(x: 0, y: 0.03, width: 1, height: 0.97))

    /// Overlay opacity for a dim level in percent (0…100).
    public static func dimOpacity(percent: Double) -> Double { min(max(percent, 0), 100) * 0.0085 }

    /// `rect` (top-left origin points inside `frame`) as a unit rect. Pure.
    public static func unitRect(_ rect: CGRect, in frame: CGRect) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return .zero }
        return CGRect(x: (rect.minX - frame.minX) / frame.width, y: (rect.minY - frame.minY) / frame.height,
                      width: rect.width / frame.width, height: rect.height / frame.height)
    }

    /// `unit` scaled into `size` (top-left origin). Pure.
    public static func place(_ unit: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: unit.minX * size.width, y: unit.minY * size.height,
               width: unit.width * size.width, height: unit.height * size.height)
    }

    /// What VoiceOver reads: the ghost's placement in words and the window count.
    public var spokenDescription: String {
        var parts: [String] = []
        if let name { parts.append(name) }
        if let ghost { parts.append("Window will fill " + Self.placementWords(ghost)) }
        if !windows.isEmpty { parts.append("\(windows.count) window\(windows.count == 1 ? "" : "s")") }
        return parts.isEmpty ? "Display" : parts.joined(separator: ", ")
    }

    /// "the left half", "the top-right quarter", "the whole screen", "the center". Pure.
    public static func placementWords(_ unit: CGRect) -> String {
        // Tolerances leave room for the menu bar (about 3%) and a Dock on any edge (up to 8%),
        // since the rect is relative to the full frame, not the visible one.
        func fraction(_ size: CGFloat, full: CGFloat) -> String {
            let share = size / max(full, 0.01)
            if abs(share - 0.5) < 0.04 { return "half" }
            if abs(share - 1.0 / 3) < 0.04 { return "third" }
            if abs(share - 2.0 / 3) < 0.04 { return "two thirds" }
            if abs(share - 0.25) < 0.04 { return "quarter" }
            return "part"
        }
        guard unit.width > 0, unit.height > 0 else { return "the center" }
        let fullW = unit.width > 0.88, fullH = unit.height > 0.85
        if fullW && fullH { return "the whole screen" }
        let side: String? = unit.minX < 0.09 ? "left" : (unit.maxX > 0.91 ? "right" : nil)
        let edge: String? = unit.minY < 0.1 ? "top" : (unit.maxY > 0.9 ? "bottom" : nil)
        // Heights are shares of the area below the menu bar.
        let width = fraction(unit.width, full: 1)
        let height = fraction(unit.height, full: 0.97)
        if fullH, let side { return "the \(side) \(width)" }
        if fullW, let edge { return "the \(edge) \(height)" }
        if let side, let edge, width == "half", height == "half" { return "the \(edge)-\(side) quarter" }
        if let side, let edge { return "the \(edge)-\(side) corner" }
        if fullH, unit.midX > 0.4, unit.midX < 0.6 { return "the center \(width)" }
        return "the center"
    }
}

/// Draws a `MiniScreenSpec` at any size (designed at 320 × 200) with `Canvas`. Wallpaper is
/// decoded once per path off the main actor into a small thumbnail.
public struct MiniScreenView: View {
    public var spec: MiniScreenSpec
    /// False drops the wallpaper (switcher position glyphs).
    public var showsWallpaper: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var wallpaper: CGImage?

    public init(spec: MiniScreenSpec, showsWallpaper: Bool = true) {
        self.spec = spec
        self.showsWallpaper = showsWallpaper
    }

    public var body: some View {
        Canvas { context, size in
            MiniScreenRenderer.draw(spec, wallpaper: showsWallpaper ? wallpaper : nil,
                                    showsWallpaper: showsWallpaper, in: &context, size: size)
        }
        .aspectRatio(spec.aspect, contentMode: .fit)
        .task(id: showsWallpaper ? spec.wallpaperPath : nil) {
            guard showsWallpaper, let path = spec.wallpaperPath else { wallpaper = nil; return }
            wallpaper = await WallpaperThumbnails.shared.thumbnail(path: path)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spec.spokenDescription)
    }
}

/// Decodes desktop pictures to a 480 px thumbnail, once per path, off the main actor.
public actor WallpaperThumbnails {
    public static let shared = WallpaperThumbnails()
    private var cache: [String: CGImage] = [:]
    private var failed: Set<String> = []

    /// Cached by path and modification date, so a changed picture is decoded again.
    public func thumbnail(path: String, maxPixel: Int = 480) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let key = "\(path)|\(modified?.timeIntervalSince1970 ?? 0)"
        if let image = cache[key] { return image }
        if failed.contains(key) { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            failed.insert(key)
            return nil
        }
        if cache.count > 8 { cache.removeAll() }
        cache[key] = image
        return image
    }

    /// Lets pictures that failed to load be tried again (a panel is opening).
    public func forgetFailures() {
        failed.removeAll()
    }

    /// Drops every thumbnail.
    public func removeAll() {
        cache.removeAll()
        failed.removeAll()
    }
}

/// The drawing steps of spec 4.1, shared by `MiniScreenView` and offscreen renders.
@MainActor public enum MiniScreenRenderer {
    public static func draw(_ spec: MiniScreenSpec, wallpaper: CGImage?, showsWallpaper: Bool = true,
                            in context: inout GraphicsContext, size: CGSize) {
        let bounds = CGRect(origin: .zero, size: size)
        let radius = size.height * 0.04
        let bezel = Path(roundedRect: bounds, cornerRadius: radius, style: .continuous)
        // 1–2. Bezel and wallpaper.
        context.drawLayer { layer in
            layer.clip(to: bezel)
            if let wallpaper {
                let image = Image(decorative: wallpaper, scale: 1)
                let imageAspect = CGFloat(wallpaper.width) / CGFloat(max(wallpaper.height, 1))
                var rect = bounds
                if imageAspect > size.width / max(size.height, 1) {
                    rect.size.width = size.height * imageAspect
                    rect.origin.x = (size.width - rect.width) / 2
                } else {
                    rect.size.height = size.width / imageAspect
                    rect.origin.y = (size.height - rect.height) / 2
                }
                layer.addFilter(.blur(radius: 2))
                layer.draw(image, in: rect)
            } else if showsWallpaper {
                layer.fill(bezel, with: .color(Color(nsColor: .windowBackgroundColor)))
                layer.fill(bezel, with: .linearGradient(
                    Gradient(colors: [Color.accentColor.opacity(0.35), Color.accentColor.opacity(0.15)]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            } else {
                layer.fill(bezel, with: .color(Color.primary.opacity(0.06)))
            }
        }
        context.drawLayer { layer in
            layer.clip(to: bezel)
            // 3. Menu bar strip and notch.
            let visible = MiniScreenSpec.place(spec.visible, in: size)
            if visible.minY > 0.5 {
                layer.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: visible.minY)),
                           with: .color(Color.primary.opacity(0.18)))
            }
            if let notch = spec.notch {
                let rect = MiniScreenSpec.place(notch, in: size)
                layer.fill(Path(roundedRect: rect, cornerRadius: min(rect.height * 0.35, 3)), with: .color(.black))
            }
            // 4. Dock strip on the inset side.
            let dockTint = Color.primary.opacity(0.18)
            let gap = size.height * 0.008
            if size.height - visible.maxY > 1 {
                let h = size.height - visible.maxY - gap
                let w = size.width * 0.5
                layer.fill(Path(roundedRect: CGRect(x: (size.width - w) / 2, y: visible.maxY + gap / 2, width: w, height: max(h, 1)),
                                cornerRadius: 3), with: .color(dockTint))
            } else if visible.minX > 1 {
                layer.fill(Path(roundedRect: CGRect(x: gap / 2, y: size.height * 0.25, width: max(visible.minX - gap, 1),
                                                    height: size.height * 0.5), cornerRadius: 3), with: .color(dockTint))
            } else if size.width - visible.maxX > 1 {
                layer.fill(Path(roundedRect: CGRect(x: visible.maxX + gap / 2, y: size.height * 0.25,
                                                    width: max(size.width - visible.maxX - gap, 1), height: size.height * 0.5),
                                cornerRadius: 3), with: .color(dockTint))
            }
            // 5. Windows, back to front.
            for window in spec.windows {
                let rect = MiniScreenSpec.place(window.frame, in: size)
                guard rect.width > 1, rect.height > 1 else { continue }
                var windowLayer = layer
                if window.emphasis == .dimmed { windowLayer.opacity = 0.4 }
                let shape = Path(roundedRect: rect, cornerRadius: 3, style: .continuous)
                windowLayer.fill(shape, with: .color(Color(nsColor: .windowBackgroundColor).opacity(0.85)))
                windowLayer.fill(Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: min(3, rect.height))),
                                 with: .color(Color.primary.opacity(0.08)))
                windowLayer.stroke(shape, with: .color(Color.primary.opacity(0.25)), lineWidth: 0.5)
                if let path = window.iconPath {
                    let side = min(min(rect.width, rect.height) * 0.4, 28)
                    if side >= 6 {
                        let icon = Image(nsImage: IconCache.shared.icon(forFile: URL(fileURLWithPath: path)))
                        windowLayer.draw(icon, in: CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side))
                    }
                }
                if window.emphasis == .target {
                    windowLayer.stroke(shape, with: .color(.accentColor), lineWidth: 1.5)
                }
            }
            // 6. Ghost.
            if let ghost = spec.ghost {
                let rect = MiniScreenSpec.place(ghost, in: size).insetBy(dx: 0.75, dy: 0.75)
                let shape = Path(roundedRect: rect, cornerRadius: 3, style: .continuous)
                layer.fill(shape, with: .color(Color.accentColor.opacity(0.22)))
                layer.stroke(shape, with: .color(.accentColor), lineWidth: 1.5)
            }
            // 7. Dim overlay.
            if spec.dim > 0 { layer.fill(bezel, with: .color(.black.opacity(min(spec.dim, 0.85)))) }
        }
        context.stroke(bezel, with: .color(Color(nsColor: .separatorColor)), lineWidth: 1)
    }
}
