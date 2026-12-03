import AppKit
import SwiftUI

// Design tokens (spec sections 5.2 to 5.4 and 5.7): the names every target uses. The VALUES live
// in `HUDTheme.current` (HUDTheme.swift); nothing here defines a value, so a restyle never touches
// this file. Names are by role (accent, caution, muted), never by hue.

public extension Color {
    /// sRGB colour from a 24-bit hex value, `Color(hex: 0x2C6E63)`.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// The raw sRGB values of the current theme, so contrast can be computed (spec 5.9 item 1).
/// The bare accessors are the light palette; `palette(dark:)` gives either.
public enum HUDHex {
    public static func palette(dark: Bool) -> HUDTheme.Palette {
        dark ? HUDTheme.activeBox.theme.darkPalette : HUDTheme.activeBox.theme.palette
    }
    private static var p: HUDTheme.Palette { HUDTheme.activeBox.theme.palette }
    public static var void: UInt32 { p.void }
    public static var canvas: UInt32 { p.canvas }
    public static var panel: UInt32 { p.panel }
    public static var raised: UInt32 { p.raised }
    public static var inset: UInt32 { p.inset }
    public static var hairline: UInt32 { p.hairline }
    public static var lineStrong: UInt32 { p.lineStrong }
    public static var textPrimary: UInt32 { p.textPrimary }
    public static var textSecondary: UInt32 { p.textSecondary }
    public static var textTertiary: UInt32 { p.textTertiary }
    public static var accent: UInt32 { p.accent }
    public static var brand: UInt32 { p.brand }
    public static var dusk: UInt32 { p.dusk }
    public static var caution: UInt32 { p.caution }
    public static var muted: UInt32 { p.muted }
    public static var normal: UInt32 { p.normal }
    public static var warning: UInt32 { p.warning }
    public static var hcLine: UInt32 { p.hcLine }
    public static var hcTextSecondary: UInt32 { p.hcTextSecondary }

    /// Surfaces text sits on (light).
    public static var surfaces: [(name: String, hex: UInt32)] { surfaces(dark: false) }
    /// Every colour used for text or a state glyph (light).
    public static var texts: [(name: String, hex: UInt32)] { texts(dark: false) }

    /// Surfaces text sits on in an appearance. Dark also includes `void`, the Island body.
    public static func surfaces(dark: Bool) -> [(name: String, hex: UInt32)] {
        let q = palette(dark: dark)
        var list: [(name: String, hex: UInt32)] = [("canvas", q.canvas), ("panel", q.panel), ("raised", q.raised), ("inset", q.inset)]
        if dark { list.append(("void", q.void)) }
        return list
    }

    /// Every colour used for text or a state glyph in an appearance.
    public static func texts(dark: Bool) -> [(name: String, hex: UInt32)] {
        let q = palette(dark: dark)
        return [("textPrimary", q.textPrimary), ("textSecondary", q.textSecondary), ("textTertiary", q.textTertiary),
                ("accent", q.accent), ("dusk", q.dusk), ("caution", q.caution), ("muted", q.muted),
                ("normal", q.normal), ("warning", q.warning), ("hcLine", q.hcLine),
                ("hcTextSecondary", q.hcTextSecondary)]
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
    /// A colour that resolves to the light or dark value by the view's colour scheme.
    public static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: nsColor(light: light, dark: dark))
    }

    /// The AppKit twin of `dynamic`, for window chrome that is not SwiftUI.
    public static func nsColor(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return nsColor(hex: isDark ? dark : light)
        }
    }

    /// `nsColor(light:dark:)` with a different opacity per appearance (the panel tint over the
    /// material: `panelBackgroundOpacity` and `panelBackgroundOpacityDark`).
    public static func nsColor(light: UInt32, dark: UInt32, lightAlpha: CGFloat, darkAlpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return nsColor(hex: isDark ? dark : light).withAlphaComponent(isDark ? darkAlpha : lightAlpha)
        }
    }

    /// An AppKit colour for a palette token, following the appearance it is resolved in.
    public static func nsColor(_ keyPath: KeyPath<HUDTheme.Palette, UInt32>) -> NSColor {
        nsColor(light: HUDTheme.activeBox.theme.palette[keyPath: keyPath], dark: HUDTheme.activeBox.theme.darkPalette[keyPath: keyPath])
    }

    static func nsColor(hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    private static func token(_ keyPath: KeyPath<HUDTheme.Palette, UInt32>) -> Color {
        dynamic(light: HUDTheme.activeBox.theme.palette[keyPath: keyPath], dark: HUDTheme.activeBox.theme.darkPalette[keyPath: keyPath])
    }

    // Surfaces
    public static var void: Color { token(\.void) }              // Island body: merges with the notch
    public static var canvas: Color { token(\.canvas) }          // window and page background
    public static var panel: Color { token(\.panel) }            // panel tint over the material
    public static var raised: Color { token(\.raised) }          // cards, selected rows
    public static var inset: Color { token(\.inset) }            // wells, chart beds, text fields
    // Lines (decorative)
    public static var hairline: Color { token(\.hairline) }      // dividers, grid
    public static var lineStrong: Color { token(\.lineStrong) }  // card edges, gauge tracks
    // Text
    public static var textPrimary: Color { token(\.textPrimary) }      // values, titles
    public static var textSecondary: Color { token(\.textSecondary) }  // labels, units
    public static var textTertiary: Color { token(\.textTertiary) }    // captions, ticks
    // Accents (by role)
    public static var accent: Color { token(\.accent) }          // pond: live data, selection, series 1
    public static var brand: Color { token(\.brand) }            // sage: the mark, large fills; never text
    public static var dusk: Color { token(\.dusk) }              // series 2
    public static var muted: Color { token(\.muted) }            // stone: series 3
    // States
    public static var normal: Color { token(\.normal) }
    public static var caution: Color { token(\.caution) }
    public static var warning: Color { token(\.warning) }
    // Increase Contrast substitutions
    public static var hcLine: Color { token(\.hcLine) }
    public static var hcTextSecondary: Color { token(\.hcTextSecondary) }

    /// Line colour for edges and tracks: `hcLine` under Increase Contrast.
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

    /// primary = the value itself, accent = live data and selection. Follows the colour scheme.
    public var color: Color { HUDColor.dynamic(light: hex, dark: darkHex) }

    /// Light-appearance value.
    public var hex: UInt32 { value(HUDHex.palette(dark: false)) }
    /// Dark-appearance value.
    public var darkHex: UInt32 { value(HUDHex.palette(dark: true)) }

    private func value(_ p: HUDTheme.Palette) -> UInt32 {
        switch self {
        case .primary: p.textPrimary
        case .accent: p.brand   // graphics accent: glyphs and tints, not text
        case .caution: p.caution
        case .muted: p.muted
        case .normal: p.normal
        case .warning: p.warning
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
    private static var t: HUDTheme.Typography { HUDTheme.activeBox.theme.typography }
    public static var display: Font { t.display }  // onboarding and About; one per screen
    public static var hero: Font { t.hero }        // one per card at most; use `.monospacedDigit()`
    public static var title: Font { t.title }      // panel and card titles
    public static var value: Font { t.value }
    public static var body: Font { t.body }
    public static var label: Font { t.label }      // drawn lowercase (`labelCase`), with `labelTracking`
    public static var micro: Font { t.micro }      // ticks, captions; the minimum size
    public static var prose: Font { t.prose }      // long text: Claude answers, previews, notices
    public static var keycap: Font { t.keycap }
    /// The menu bar readout's AppKit font: SF Mono, tabular by design (spec 8.1).
    public static var menuBarReadout: NSFont {
        NSFont.monospacedSystemFont(ofSize: t.menuBarReadoutSize, weight: t.menuBarReadoutWeight)
    }
    public static var labelTracking: CGFloat { t.labelTracking }
    public static var displayTracking: CGFloat { t.displayTracking }
    public static var heroTracking: CGFloat { t.heroTracking }
    public static var microTracking: CGFloat { t.microTracking }
    public static var labelCase: Text.Case? { t.labelCase }
}

public enum HUDMetrics {
    private static var s: HUDTheme.Shape { HUDTheme.activeBox.theme.shape }
    private static var x: HUDTheme.Texture { HUDTheme.activeBox.theme.texture }
    public static var radiusPanel: CGFloat { s.radiusPanel }     // continuous corners
    public static var radiusCard: CGFloat { s.radiusCard }
    public static var radiusControl: CGFloat { s.radiusControl }
    public static var radiusChip: CGFloat { s.radiusChip }       // 999: a capsule
    public static var radiusKeycap: CGFloat { s.radiusKeycap }
    public static var radiusIsland: CGFloat { s.radiusIsland }   // expanded tray, continuous
    public static var hairline: CGFloat { s.hairline }
    public static var dataStroke: CGFloat { s.dataStroke }
    public static var gaugeStroke: CGFloat { s.gaugeStroke }
    public static var grid: CGFloat { s.grid }                   // layout snaps to this
    public static var cardPadding: CGFloat { s.cardPadding }
    public static var cardGap: CGFloat { s.cardGap }
    public static var panelMargin: CGFloat { s.panelMargin }
    public static var focusRing: CGFloat { s.focusRing }
    public static var bracket: CGFloat { s.bracket }             // 0: not drawn
    public static var bracketInset: CGFloat { s.bracketInset }
    public static var statusLineHeight: CGFloat { s.statusLineHeight }
    public static var backgroundGrid: CGFloat { s.backgroundGrid }
    public static var glowRadius: CGFloat { x.glowRadius }
    public static var glowOpacity: Double { x.glowOpacity }
    public static var panelBackgroundOpacity: Double { x.panelBackgroundOpacity }
    public static var panelBackgroundOpacityDark: Double { x.panelBackgroundOpacityDark }
    public static var gridOpacity: Double { x.gridOpacity }
    public static var scanlineOpacity: Double { x.scanlineOpacity }
    public static var scanlineSpacing: CGFloat { x.scanlineSpacing }
    public static var chartFillOpacity: Double { x.chartFillOpacity }
    public static var shadowRadius: CGFloat { x.shadowRadius }
    public static var shadowY: CGFloat { x.shadowY }
    public static var shadowOpacity: Double { x.shadowOpacity }
    public static var shadowOpacityDark: Double { x.shadowOpacityDark }
    /// Focus ring width: one point wider under Increase Contrast.
    public static func focusRing(_ a11y: HUDAccessibility) -> CGFloat { a11y.increaseContrast ? s.focusRing + 1 : s.focusRing }
}

public enum HUDMotion {
    private static var m: HUDTheme.Motion { HUDTheme.activeBox.theme.motion }
    public static var snap: Animation { m.snap }        // "settle": selection, focus, panel resize
    public static var island: Animation { m.island }    // Island morph
    public static var value: Animation { m.value }      // number and bar changes
    public static var sweep: Animation { m.sweep }      // "tide": gauge arcs, tapes, at 1 Hz and slower
    public static var fade: Animation { m.fade }        // the Reduce Motion substitute for all of the above
    public static var appear: Animation { m.appear }    // "surface": a panel appearing
    public static var leave: Animation { m.leave }      // "sink": a panel leaving
    public static var ripple: Animation { m.ripple }    // one ring
    public static var rippleGap: Double { m.rippleGap }
    public static var rippleScale: CGFloat { m.rippleScale }
    public static var rippleOpacity: Double { m.rippleOpacity }
    public static var surfaceScale: CGFloat { m.surfaceScale }
    public static var surfaceBlur: CGFloat { m.surfaceBlur }
    public static var breathLow: Double { m.breathLow }
    public static var bootStagger: Double { m.bootStagger }        // per row
    public static var bootStaggerCap: Double { m.bootStaggerCap }  // in total

    public enum Kind: Sendable, CaseIterable { case snap, island, value, sweep, fade, appear, leave, ripple }

    public enum BreathKind: Sendable, CaseIterable { case resting, working, waiting }

    /// The animation to use for `kind`: under Reduce Motion every spring and curve becomes `fade`.
    /// Components never pick an animation any other way.
    public static func resolved(_ kind: Kind, for a11y: HUDAccessibility) -> Animation {
        if a11y.reduceMotion { return fade }
        switch kind {
        case .snap: return snap
        case .island: return island
        case .value: return value
        case .sweep: return sweep
        case .fade: return fade
        case .appear: return appear
        case .leave: return leave
        case .ripple: return ripple
        }
    }

    /// The finite breath group for a state; empty under Reduce Motion (the element is simply lit).
    public static func breath(_ kind: BreathKind, for a11y: HUDAccessibility) -> BreathGroup {
        if a11y.reduceMotion { return .none }
        switch kind {
        case .resting: return m.breath
        case .working: return m.breathWorking
        case .waiting: return m.breathWaiting
        }
    }

    /// Delay before row `index` settles up in the appear sequence; 0 under Reduce Motion.
    public static func bootDelay(row index: Int, for a11y: HUDAccessibility) -> Double {
        guard !a11y.reduceMotion, index > 0 else { return 0 }
        return min(Double(index) * bootStagger, bootStaggerCap)
    }

    /// Whether numbers roll (`.contentTransition(.numericText())`) and gauges fill from zero.
    public static func allowsDecorativeMotion(_ a11y: HUDAccessibility) -> Bool { !a11y.reduceMotion }

    /// How many rings a "pulse" sends (a new urgent activity, a newly lit light); none under Reduce Motion.
    public static func pulseCount(for a11y: HUDAccessibility) -> Int { a11y.reduceMotion ? 0 : m.pulseCount }
}
