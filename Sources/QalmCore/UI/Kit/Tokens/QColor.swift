import AppKit
import SwiftUI
import Synchronization

/// Every colour role a theme supplies or derives (UI-PRD 3.2.1).
public enum QColorRole: String, CaseIterable, Sendable {
    // Authored
    case base, plateSolid, well, line, hairline
    case textPrimary, textSecondary, textTertiary
    /// Accent for text on token surfaces (4.5:1).
    case accent
    /// Accent for filled controls and the selection tint.
    case accentFill
    /// Text on a full `accentFill`.
    case onAccent
    /// Accent for lines, arcs, glyphs, sparklines and the selection edge: the graphics accent,
    /// derived per appearance so it reaches 3:1 on the worst-case body and plate (rev 2.1, N2).
    case accentGraphic
    case series2, series3
    case normal, caution, warning
    // Derived (computed, never authored)
    /// `base` at `bodyOpacity`: the smoked scrim between the bands.
    case body
    /// The plate overlay drawn on `body` (dark: base 50%; light: white 55%).
    case plate
    /// The selection tint drawn on a plate: `accentFill` at 30% / 14%.
    case selection
    /// The selection's 1 pt edge: solid `accentGraphic` (rev 2.1, N3).
    case selectionEdge
    /// `textPrimary` at 6%.
    case hover
    /// `base` at 84% / 86%: the desktop element disc.
    case lensScrim
    /// `accent` at 50%, the live-light shadow colour (dark only; clear when not allowed).
    case glow
    /// State colour at 14%, the wash behind a status line.
    case normalWash, cautionWash, warningWash
}

/// A Lumen colour as a `ShapeStyle` that resolves from `\.qTheme`:
/// `Text("82").foregroundStyle(QColor.textPrimary)`.
public struct QColor: ShapeStyle, Sendable, Equatable {
    public let role: QColorRole
    public init(_ role: QColorRole) { self.role = role }

    public func resolve(in environment: EnvironmentValues) -> Color {
        environment.qTheme.color(role)
    }

    public static let base = QColor(.base)
    public static let plateSolid = QColor(.plateSolid)
    public static let well = QColor(.well)
    public static let line = QColor(.line)
    public static let hairline = QColor(.hairline)
    public static let textPrimary = QColor(.textPrimary)
    public static let textSecondary = QColor(.textSecondary)
    public static let textTertiary = QColor(.textTertiary)
    public static let accent = QColor(.accent)
    public static let accentFill = QColor(.accentFill)
    public static let onAccent = QColor(.onAccent)
    public static let accentGraphic = QColor(.accentGraphic)
    public static let series2 = QColor(.series2)
    public static let series3 = QColor(.series3)
    public static let normal = QColor(.normal)
    public static let caution = QColor(.caution)
    public static let warning = QColor(.warning)
    public static let body = QColor(.body)
    public static let plate = QColor(.plate)
    public static let selection = QColor(.selection)
    public static let selectionEdge = QColor(.selectionEdge)
    public static let hover = QColor(.hover)
    public static let lensScrim = QColor(.lensScrim)
    public static let glow = QColor(.glow)

    /// The colour of a metric state.
    public static func state(_ state: MetricState) -> QColor {
        switch state {
        case .normal: normal
        case .caution: caution
        case .warning: warning
        }
    }

    /// The wash behind a status line in a state.
    public static func wash(_ state: MetricState) -> QColor {
        switch state {
        case .normal: QColor(.normalWash)
        case .caution: QColor(.cautionWash)
        case .warning: QColor(.warningWash)
        }
    }
}

public extension Color {
    /// An sRGB colour from 24-bit hex and an opacity, the Lumen colour constructor.
    static func q(_ hex: UInt32, _ opacity: Double = 1) -> Color { Color(hex: hex, opacity: opacity) }
}

public extension NSColor {
    /// An sRGB AppKit colour from 24-bit hex.
    static func q(_ hex: UInt32, _ opacity: Double = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: CGFloat(opacity))
    }

    /// The 24-bit sRGB hex of this colour (alpha ignored). Dynamic colours resolve in the
    /// current drawing appearance.
    var qHex: UInt32 {
        guard let c = usingColorSpace(.sRGB) else { return 0 }
        func b(_ v: CGFloat) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        return b(c.redComponent) << 16 | b(c.greenComponent) << 8 | b(c.blueComponent)
    }
}

/// WCAG 2.x contrast and sRGB compositing, the math behind UI-PRD 3.2.4.
public enum QContrast {
    /// Relative luminance of an sRGB hex colour.
    public static func luminance(_ hex: UInt32) -> Double {
        func channel(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((hex >> 16) & 0xFF) + 0.7152 * channel((hex >> 8) & 0xFF) + 0.0722 * channel(hex & 0xFF)
    }

    /// Contrast ratio, 1...21.
    public static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `top` at `opacity` over an opaque `bottom`, per sRGB channel, rounded to 8 bits.
    /// `opacity` is clamped to 0...1 (NaN counts as 0), so a bad theme value can never trap.
    public static func composite(_ top: UInt32, opacity rawOpacity: Double, over bottom: UInt32) -> UInt32 {
        let opacity = rawOpacity.isNaN ? 0 : min(max(rawOpacity, 0), 1)
        func ch(_ shift: UInt32) -> UInt32 {
            let t = Double((top >> shift) & 0xFF), b = Double((bottom >> shift) & 0xFF)
            return UInt32((t * opacity + b * (1 - opacity)).rounded()) & 0xFF
        }
        return ch(16) << 16 | ch(8) << 8 | ch(0)
    }

    /// Black or white, whichever contrasts more with `fill`.
    public static func bestOn(_ fill: UInt32) -> UInt32 {
        ratio(0x000000, fill) >= ratio(0xFFFFFF, fill) ? 0x000000 : 0xFFFFFF
    }

    /// `color` moved in HSL lightness (lighter when `lighten`, darker otherwise) in 1% steps
    /// until it reaches `target` against every colour in `against`. Hue and saturation are kept.
    /// Returns `color` unchanged when it already passes.
    public static func adjusted(_ color: UInt32, toReach target: Double, against: [UInt32], lighten: Bool) -> UInt32 {
        func passes(_ c: UInt32) -> Bool { against.allSatisfy { ratio(c, $0) >= target } }
        if passes(color) { return color }
        var (h, s, l) = hsl(color)
        for _ in 0..<100 {
            l = min(max(l + (lighten ? 0.01 : -0.01), 0), 1)
            let c = fromHSL(h, s, l)
            if passes(c) { return c }
            if l == 0 || l == 1 { break }
        }
        return lighten ? 0xFFFFFF : 0x000000
    }

    static func hsl(_ hex: UInt32) -> (Double, Double, Double) {
        let r = Double((hex >> 16) & 0xFF) / 255, g = Double((hex >> 8) & 0xFF) / 255, b = Double(hex & 0xFF) / 255
        let mx = max(r, g, b), mn = min(r, g, b)
        let l = (mx + mn) / 2
        guard mx != mn else { return (0, 0, l) }
        let d = mx - mn
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == r { h = (g - b) / d + (g < b ? 6 : 0) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h /= 6
        return (h, s, l)
    }

    static func fromHSL(_ h: Double, _ s: Double, _ l: Double) -> UInt32 {
        func b(_ v: Double) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        guard s > 0 else { return b(l) << 16 | b(l) << 8 | b(l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func hue(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1 / 6 { return p + (q - p) * 6 * t }
            if t < 1 / 2 { return q }
            if t < 2 / 3 { return p + (q - p) * (2 / 3 - t) * 6 }
            return p
        }
        return b(hue(h + 1 / 3)) << 16 | b(hue(h)) << 8 | b(hue(h - 1 / 3))
    }
}

/// The user's macOS accent, for the `system` theme.
public enum QSystemAccent {
    /// The default (blue) accent per appearance, used when no live value is available.
    public static func fallback(_ scheme: QScheme) -> UInt32 { scheme == .dark ? 0x0A84FF : 0x007AFF }

    /// The macOS accent palette (blue, purple, pink, red, orange, yellow, green, graphite) per
    /// appearance: the samples every `system`-theme contrast check runs against.
    public static func samples(_ scheme: QScheme) -> [UInt32] {
        scheme == .dark
            ? [0x0A84FF, 0xBF5AF2, 0xFF375F, 0xFF453A, 0xFF9F0A, 0xFFD60A, 0x32D74B, 0x8C8C8C]
            : [0x007AFF, 0xAF52DE, 0xFF2D55, 0xFF3B30, 0xFF9500, 0xFFCC00, 0x28CD41, 0x8E8E93]
    }

    /// `NSColor.controlAccentColor` resolved in `scheme`, read now.
    public static func current(_ scheme: QScheme) -> UInt32 {
        var out = fallback(scheme)
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        appearance?.performAsCurrentDrawingAppearance { out = NSColor.controlAccentColor.qHex }
        return out
    }

    // MARK: Live accent, cached and event-driven

    private struct Snapshot: Sendable { var dark: UInt32; var light: UInt32; var generation: Int }
    private static let snapshot = Mutex<Snapshot?>(nil)

    private final class ObserverBox: @unchecked Sendable { var token: (any NSObjectProtocol)? }
    /// Registered once, on first use: refreshes the cached accent when macOS posts
    /// `NSColor.systemColorsDidChangeNotification` (the user changed the accent). No polling.
    private static let observer: ObserverBox = {
        let box = ObserverBox()
        box.token = NotificationCenter.default.addObserver(
            forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: nil
        ) { _ in QSystemAccent.refresh() }
        return box
    }()

    /// The user's accent in `scheme`, from a cache that every path shares (bridge colours,
    /// `ResolvedTheme.live`, theme roots), so they always agree.
    public static func live(_ scheme: QScheme) -> UInt32 {
        _ = observer
        if let s = snapshot.withLock({ $0 }) { return scheme == .dark ? s.dark : s.light }
        refresh()
        return snapshot.withLock { $0.map { scheme == .dark ? $0.dark : $0.light } } ?? fallback(scheme)
    }

    /// Bumped on every refresh; part of the bridge cache key.
    public static var generation: Int { snapshot.withLock { $0?.generation ?? 0 } }

    /// Re-reads the accent for both appearances.
    public static func refresh() {
        let dark = current(.dark), light = current(.light)
        snapshot.withLock { s in
            s = Snapshot(dark: dark, light: light, generation: (s?.generation ?? 0) + 1)
        }
    }
}
