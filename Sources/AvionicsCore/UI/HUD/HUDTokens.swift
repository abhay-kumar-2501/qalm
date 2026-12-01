import SwiftUI

// Design tokens (spec sections 5.2 to 5.4 and 5.7): the names every target uses. The VALUES live
// in `HUDTheme.current` (HUDTheme.swift) and are provisional; nothing here defines a value, so a
// restyle never touches this file. Names are by role (accent, caution, muted), never by hue.

public extension Color {
    /// sRGB colour from a 24-bit hex value, `Color(hex: 0x22D3EE)`.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// The raw sRGB values of the current theme, so contrast can be computed (spec 5.9 item 1).
public enum HUDHex {
    private static var p: HUDTheme.Palette { HUDTheme.current.palette }
    public static var void: UInt32 { p.void }
    public static var panel: UInt32 { p.panel }
    public static var raised: UInt32 { p.raised }
    public static var inset: UInt32 { p.inset }
    public static var hairline: UInt32 { p.hairline }
    public static var lineStrong: UInt32 { p.lineStrong }
    public static var textPrimary: UInt32 { p.textPrimary }
    public static var textSecondary: UInt32 { p.textSecondary }
    public static var textTertiary: UInt32 { p.textTertiary }
    public static var accent: UInt32 { p.accent }
    public static var caution: UInt32 { p.caution }
    public static var muted: UInt32 { p.muted }
    public static var normal: UInt32 { p.normal }
    public static var warning: UInt32 { p.warning }
    public static var hcLine: UInt32 { p.hcLine }
    public static var hcTextSecondary: UInt32 { p.hcTextSecondary }

    /// Surfaces text sits on.
    public static var surfaces: [(name: String, hex: UInt32)] { [("panel", panel), ("raised", raised), ("inset", inset)] }
    /// Every colour used for text or a state glyph.
    public static var texts: [(name: String, hex: UInt32)] {
        [("textPrimary", textPrimary), ("textSecondary", textSecondary), ("textTertiary", textTertiary),
         ("accent", accent), ("caution", caution), ("muted", muted), ("normal", normal), ("warning", warning),
         ("hcTextSecondary", hcTextSecondary)]
    }

    /// WCAG 2 relative luminance of an sRGB hex colour.
    public static func luminance(_ hex: UInt32) -> Double {
        func channel(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((hex >> 16) & 0xFF) + 0.7152 * channel((hex >> 8) & 0xFF) + 0.0722 * channel(hex & 0xFF)
    }

    /// WCAG 2 contrast ratio between two colours (1...21).
    public static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}

public enum HUDColor {
    // Surfaces
    public static var void: Color { Color(hex: HUDHex.void) }              // Island body: merges with the notch
    public static var panel: Color { Color(hex: HUDHex.panel) }            // panel background
    public static var raised: Color { Color(hex: HUDHex.raised) }          // cards, selected rows
    public static var inset: Color { Color(hex: HUDHex.inset) }            // wells, sparkline beds, text fields
    // Lines (decorative)
    public static var hairline: Color { Color(hex: HUDHex.hairline) }      // dividers, grid
    public static var lineStrong: Color { Color(hex: HUDHex.lineStrong) }  // card borders, brackets
    // Text
    public static var textPrimary: Color { Color(hex: HUDHex.textPrimary) }      // values, titles
    public static var textSecondary: Color { Color(hex: HUDHex.textSecondary) }  // labels, units
    public static var textTertiary: Color { Color(hex: HUDHex.textTertiary) }    // captions, ticks
    // Accents (by role)
    public static var accent: Color { Color(hex: HUDHex.accent) }          // live data, selection, series 1
    public static var muted: Color { Color(hex: HUDHex.muted) }            // series 3
    // States
    public static var normal: Color { Color(hex: HUDHex.normal) }
    public static var caution: Color { Color(hex: HUDHex.caution) }        // caution, series 2
    public static var warning: Color { Color(hex: HUDHex.warning) }
    // Increase Contrast substitutions
    public static var hcLine: Color { Color(hex: HUDHex.hcLine) }
    public static var hcTextSecondary: Color { Color(hex: HUDHex.hcTextSecondary) }

    /// Line colour for borders and brackets: `hcLine` under Increase Contrast.
    public static func line(_ a11y: HUDAccessibility) -> Color { a11y.increaseContrast ? hcLine : lineStrong }
    /// Divider colour: `hcLine` under Increase Contrast.
    public static func divider(_ a11y: HUDAccessibility) -> Color { a11y.increaseContrast ? hcLine : hairline }
    /// Secondary text: `hcTextSecondary` under Increase Contrast.
    public static func secondaryText(_ a11y: HUDAccessibility) -> Color { a11y.increaseContrast ? hcTextSecondary : textSecondary }

    /// The colour of a metric state (spec 5.2): normal, caution, warning.
    public static func state(_ state: MetricState) -> Color {
        switch state {
        case .normal: normal
        case .caution: caution
        case .warning: warning
        }
    }
}

/// A colour by role, for activities and components.
public enum HUDTint: Sendable, Equatable, CaseIterable {
    case primary, accent, caution, muted, normal, warning

    /// primary = the value itself, accent = live data and selection.
    public var color: Color { Color(hex: hex) }

    public var hex: UInt32 {
        switch self {
        case .primary: HUDHex.textPrimary
        case .accent: HUDHex.accent
        case .caution: HUDHex.caution
        case .muted: HUDHex.muted
        case .normal: HUDHex.normal
        case .warning: HUDHex.warning
        }
    }
}

public extension MetricState {
    /// The glyph that carries state without colour (spec 5.2): ▲ for caution, ✕ for warning.
    var glyph: String? {
        switch self {
        case .normal: nil
        case .caution: "▲"
        case .warning: "✕"
        }
    }

    var tint: HUDTint {
        switch self {
        case .normal: .normal
        case .caution: .caution
        case .warning: .warning
        }
    }
}

public enum HUDFont {
    private static var t: HUDTheme.Typography { HUDTheme.current.typography }
    public static var hero: Font { t.hero }        // one per card at most
    public static var value: Font { t.value }
    public static var body: Font { t.body }
    public static var label: Font { t.label }      // UPPERCASE, with `labelTracking`
    public static var micro: Font { t.micro }      // ticks, captions; the minimum size
    public static var prose: Font { t.prose }      // long text: Claude answers, previews, notices
    public static var keycap: Font { t.keycap }
    /// Tracking for `label` text, which is always uppercase.
    public static var labelTracking: CGFloat { t.labelTracking }
}

public enum HUDMetrics {
    private static var s: HUDTheme.Shape { HUDTheme.current.shape }
    private static var x: HUDTheme.Texture { HUDTheme.current.texture }
    public static var radiusPanel: CGFloat { s.radiusPanel }     // continuous corners
    public static var radiusCard: CGFloat { s.radiusCard }
    public static var radiusChip: CGFloat { s.radiusChip }
    public static var radiusKeycap: CGFloat { s.radiusKeycap }
    public static var radiusIsland: CGFloat { s.radiusIsland }   // expanded tray, continuous
    public static var hairline: CGFloat { s.hairline }
    public static var dataStroke: CGFloat { s.dataStroke }
    public static var gaugeStroke: CGFloat { s.gaugeStroke }
    public static var grid: CGFloat { s.grid }                   // layout snaps to this
    public static var cardPadding: CGFloat { s.cardPadding }
    public static var bracket: CGFloat { s.bracket }             // corner bracket arm length
    public static var bracketInset: CGFloat { s.bracketInset }   // corner brackets inset from the panel corners
    public static var statusLineHeight: CGFloat { s.statusLineHeight }
    public static var backgroundGrid: CGFloat { s.backgroundGrid }
    public static var glowRadius: CGFloat { x.glowRadius }
    public static var glowOpacity: Double { x.glowOpacity }
    public static var panelBackgroundOpacity: Double { x.panelBackgroundOpacity }
    public static var gridOpacity: Double { x.gridOpacity }
    public static var scanlineOpacity: Double { x.scanlineOpacity }
    public static var scanlineSpacing: CGFloat { x.scanlineSpacing }
}

public enum HUDMotion {
    private static var m: HUDTheme.Motion { HUDTheme.current.motion }
    public static var snap: Animation { m.snap }        // selection, focus, panel resize
    public static var island: Animation { m.island }    // Island morph
    public static var value: Animation { m.value }      // number and bar changes
    public static var sweep: Animation { m.sweep }      // gauge arcs, tapes, at 1 Hz and slower
    public static var fade: Animation { m.fade }        // the Reduce Motion substitute for all of the above
    public static var bootStagger: Double { m.bootStagger }        // per row
    public static var bootStaggerCap: Double { m.bootStaggerCap }  // in total

    public enum Kind: Sendable, CaseIterable { case snap, island, value, sweep, fade }

    /// The animation to use for `kind`: under Reduce Motion every spring and sweep becomes `fade`.
    /// Components never pick an animation any other way.
    public static func resolved(_ kind: Kind, for a11y: HUDAccessibility) -> Animation {
        if a11y.reduceMotion { return fade }
        switch kind {
        case .snap: return snap
        case .island: return island
        case .value: return value
        case .sweep: return sweep
        case .fade: return fade
        }
    }

    /// Delay before row `index` fades up in the appear sequence; 0 under Reduce Motion.
    public static func bootDelay(row index: Int, for a11y: HUDAccessibility) -> Double {
        guard !a11y.reduceMotion, index > 0 else { return 0 }
        return min(Double(index) * bootStagger, bootStaggerCap)
    }

    /// Whether numbers roll (`.contentTransition(.numericText())`) and gauges sweep from zero.
    public static func allowsDecorativeMotion(_ a11y: HUDAccessibility) -> Bool { !a11y.reduceMotion }

    /// How many times a pulse may run (a new activity, a newly lit light); none under Reduce Motion.
    public static func pulseCount(for a11y: HUDAccessibility) -> Int { a11y.reduceMotion ? 0 : m.pulseCount }
}
