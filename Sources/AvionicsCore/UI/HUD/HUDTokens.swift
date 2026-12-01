import SwiftUI

// Avionics HUD design tokens, spec sections 5.2 to 5.4 and 5.7. Every target uses these; no
// target defines its own colours, fonts, radii or animations.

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

/// The raw sRGB values behind `HUDColor`, so contrast can be computed (spec 5.9 item 1).
public enum HUDHex {
    public static let void: UInt32 = 0x000000
    public static let panel: UInt32 = 0x0B0F14
    public static let raised: UInt32 = 0x131A23
    public static let inset: UInt32 = 0x070A0E
    public static let hairline: UInt32 = 0x1E2A38
    public static let lineStrong: UInt32 = 0x35495F
    public static let textPrimary: UInt32 = 0xE6F1FF
    public static let textSecondary: UInt32 = 0x9DB0C4
    public static let textTertiary: UInt32 = 0x74889F
    public static let cyan: UInt32 = 0x22D3EE
    public static let amber: UInt32 = 0xF59E0B
    public static let ice: UInt32 = 0x7FA8C9
    public static let normal: UInt32 = 0x34D399
    public static let warning: UInt32 = 0xFB7185
    public static let hcLine: UInt32 = 0x6B89A8
    public static let hcTextSecondary: UInt32 = 0xC9D6E3

    /// Surfaces text sits on.
    public static let surfaces: [(name: String, hex: UInt32)] = [("panel", panel), ("raised", raised), ("inset", inset)]
    /// Every colour used for text or a state glyph.
    public static let texts: [(name: String, hex: UInt32)] = [
        ("textPrimary", textPrimary), ("textSecondary", textSecondary), ("textTertiary", textTertiary),
        ("cyan", cyan), ("amber", amber), ("ice", ice), ("normal", normal), ("warning", warning),
        ("hcTextSecondary", hcTextSecondary),
    ]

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
    public static let void       = Color(hex: HUDHex.void)        // Island body: merges with the notch
    public static let panel      = Color(hex: HUDHex.panel)       // panel background (over blur at 0.88 opacity)
    public static let raised     = Color(hex: HUDHex.raised)      // cards, selected rows
    public static let inset      = Color(hex: HUDHex.inset)       // wells, sparkline beds, text fields
    // Lines
    public static let hairline   = Color(hex: HUDHex.hairline)    // dividers, grid              1.3:1 (decorative)
    public static let lineStrong = Color(hex: HUDHex.lineStrong)  // card borders, brackets      2.1:1 (decorative)
    // Text
    public static let textPrimary   = Color(hex: HUDHex.textPrimary)   // values, titles            16.8:1
    public static let textSecondary = Color(hex: HUDHex.textSecondary) // labels, units              8.6:1
    public static let textTertiary  = Color(hex: HUDHex.textTertiary)  // captions, ticks            5.3:1
    // Accents
    public static let cyan   = Color(hex: HUDHex.cyan)        // live data, selection      10.6:1
    public static let amber  = Color(hex: HUDHex.amber)       // caution, series 2          8.9:1
    public static let ice    = Color(hex: HUDHex.ice)         // series 3 (E-cores), muted  7.6:1
    // States
    public static let normal  = Color(hex: HUDHex.normal)     //                           10.0:1
    public static let caution = amber
    public static let warning = Color(hex: HUDHex.warning)    //                            7.1:1
    // Increase Contrast substitutions
    public static let hcLine          = Color(hex: HUDHex.hcLine)           // 5.3:1
    public static let hcTextSecondary = Color(hex: HUDHex.hcTextSecondary)  // 13.0:1

    /// Line colour for borders and brackets: `hcLine` under Increase Contrast.
    public static func line(_ a11y: HUDAccessibility) -> Color { a11y.increaseContrast ? hcLine : lineStrong }
    /// Divider colour: `hcLine` under Increase Contrast.
    public static func divider(_ a11y: HUDAccessibility) -> Color { a11y.increaseContrast ? hcLine : hairline }
    /// Secondary text: `hcTextSecondary` under Increase Contrast.
    public static func secondaryText(_ a11y: HUDAccessibility) -> Color { a11y.increaseContrast ? hcTextSecondary : textSecondary }

    /// The colour of a metric state (spec 5.2): normal green, caution amber, warning red.
    public static func state(_ state: MetricState) -> Color {
        switch state {
        case .normal: normal
        case .caution: caution
        case .warning: warning
        }
    }
}

public enum HUDTint: Sendable, Equatable, CaseIterable {
    case primary, accent, amber, ice, normal, warning

    /// primary = the value itself (white), accent = cyan (live data, selection).
    public var color: Color {
        switch self {
        case .primary: HUDColor.textPrimary
        case .accent: HUDColor.cyan
        case .amber: HUDColor.amber
        case .ice: HUDColor.ice
        case .normal: HUDColor.normal
        case .warning: HUDColor.warning
        }
    }

    public var hex: UInt32 {
        switch self {
        case .primary: HUDHex.textPrimary
        case .accent: HUDHex.cyan
        case .amber: HUDHex.amber
        case .ice: HUDHex.ice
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
        case .caution: .amber
        case .warning: .warning
        }
    }
}

public enum HUDFont {
    public static let hero    = Font.system(size: 30, weight: .medium,   design: .monospaced)  // one per card at most
    public static let value   = Font.system(size: 15, weight: .medium,   design: .monospaced)
    public static let body    = Font.system(size: 13, weight: .regular,  design: .monospaced)
    public static let label   = Font.system(size: 10, weight: .semibold, design: .monospaced)  // UPPERCASE, tracking 0.8
    public static let micro   = Font.system(size: 9,  weight: .medium,   design: .monospaced)  // ticks, captions; the minimum size
    public static let prose   = Font.system(size: 13, weight: .regular,  design: .default)     // Claude text, clipboard previews, notices
    public static let keycap  = Font.system(size: 12, weight: .semibold, design: .rounded)

    /// Tracking for `label` text, which is always uppercase.
    public static let labelTracking: CGFloat = 0.8
}

public enum HUDMetrics {
    public static let radiusPanel: CGFloat  = 10    // continuous corners
    public static let radiusCard: CGFloat   = 6
    public static let radiusChip: CGFloat   = 3
    public static let radiusKeycap: CGFloat = 5
    public static let radiusIsland: CGFloat = 22    // expanded tray, continuous
    public static let hairline: CGFloat     = 1
    public static let dataStroke: CGFloat   = 2
    public static let gaugeStroke: CGFloat  = 1.5
    public static let grid: CGFloat         = 8     // every size and gap is a multiple of 4; layout snaps to 8
    public static let cardPadding: CGFloat  = 12
    public static let bracket: CGFloat      = 10    // reticle bracket arm length

    // From 5.5 and 5.6.
    public static let bracketInset: CGFloat = 6     // reticle brackets inset from the panel corners
    public static let statusLineHeight: CGFloat = 22
    public static let backgroundGrid: CGFloat = 24  // dashboard grid square
    public static let glowRadius: CGFloat = 6
    public static let glowOpacity: Double = 0.45
    public static let panelBackgroundOpacity: Double = 0.88
}

public enum HUDMotion {
    public static let snap    = Animation.spring(response: 0.28, dampingFraction: 0.86)   // selection, focus, panel resize
    public static let island  = Animation.spring(response: 0.42, dampingFraction: 0.78)   // Island morph, one small overshoot
    public static let value   = Animation.linear(duration: 0.12)                          // number and bar changes
    public static let sweep   = Animation.easeOut(duration: 0.35)                         // gauge arcs, tapes, the horizon, at 1 Hz and slower
    public static let fade    = Animation.easeOut(duration: 0.12)                         // the Reduce Motion substitute for all of the above
    public static let bootStagger: Double = 0.02                                          // per row, capped at 0.2 s in total
    public static let bootStaggerCap: Double = 0.2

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

    /// Delay before row `index` fades up in the boot sequence; 0 under Reduce Motion.
    public static func bootDelay(row index: Int, for a11y: HUDAccessibility) -> Double {
        guard !a11y.reduceMotion, index > 0 else { return 0 }
        return min(Double(index) * bootStagger, bootStaggerCap)
    }

    /// Whether numbers roll (`.contentTransition(.numericText())`) and gauges sweep from zero.
    public static func allowsDecorativeMotion(_ a11y: HUDAccessibility) -> Bool { !a11y.reduceMotion }

    /// How many times a pulse may run (a new activity, a newly lit lamp): twice, none under Reduce Motion.
    public static func pulseCount(for a11y: HUDAccessibility) -> Int { a11y.reduceMotion ? 0 : 2 }
}
