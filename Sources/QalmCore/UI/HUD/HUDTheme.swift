import AppKit
import SwiftUI

/// A finite run of breaths: `count` cycles, each `decay` times as deep as the last, then stillness
/// (BRAND.md 10.5). Nothing in qalm breathes forever.
public struct BreathGroup: Sendable, Equatable {
    /// Seconds per breath.
    public var cycle: Double
    /// Fraction of the cycle spent breathing in (0.4: 4 s in, 6 s out at the resting rate).
    public var inhale: Double
    /// At most six.
    public var count: Int
    /// Amplitude multiplier from one breath to the next.
    public var decay: Double

    public init(cycle: Double, inhale: Double, count: Int, decay: Double) {
        self.cycle = cycle
        self.inhale = inhale
        self.count = min(max(count, 0), 6)
        self.decay = decay
    }

    /// Total time the group runs.
    public var duration: Double { cycle * Double(count) }

    /// Amplitude of breath `index` (0-based): 1, decay, decay^2, ...
    public func amplitude(_ index: Int) -> Double { pow(decay, Double(index)) }

    /// The group that never runs, used under Reduce Motion.
    public static let none = BreathGroup(cycle: 10, inhale: 0.4, count: 0, decay: 0.8)
}

/// Every visual VALUE of the design system in one place: palette, type, shape, texture and motion.
///
/// The token namespaces (`HUDHex`, `HUDColor`, `HUDFont`, `HUDMetrics`, `HUDMotion`) and every
/// component read from `HUDTheme.current`, so a restyle is an edit to this file alone. The qalm
/// values are docs/BRAND.md section 9 and 10 and docs/V2-SPEC.md section 5: a still pond with a
/// single ripple. Panels follow the system appearance (`palette` light, `darkPalette` dark);
/// the Island alone is always dark.
public struct HUDTheme: Sendable {
    public struct Palette: Sendable, Equatable {
        // Surfaces
        public var void: UInt32            // the Island body, merges with the notch
        public var canvas: UInt32          // window and page background
        public var panel: UInt32           // panel tint over the material
        public var raised: UInt32          // cards, selected rows
        public var inset: UInt32           // wells, chart beds, text fields
        // Lines
        public var hairline: UInt32
        public var lineStrong: UInt32
        // Text
        public var textPrimary: UInt32
        public var textSecondary: UInt32
        public var textTertiary: UInt32
        // Accent and series
        public var accent: UInt32          // pond: live data, selection, series 1
        public var brand: UInt32           // sage: the mark, large fills; never text
        public var dusk: UInt32            // series 2
        public var caution: UInt32         // honey
        public var muted: UInt32           // stone: series 3
        // States
        public var normal: UInt32
        public var warning: UInt32
        // Increase Contrast substitutions
        public var hcLine: UInt32
        public var hcTextSecondary: UInt32
    }

    public struct Typography: Sendable {
        public var display: Font
        public var hero: Font
        public var title: Font
        public var value: Font
        public var body: Font
        public var label: Font
        public var micro: Font
        public var prose: Font
        public var keycap: Font
        /// The menu bar readout (spec 8.1) is AppKit text on a status button: SF Mono at this size
        /// and weight (`HUDFont.menuBarReadout`).
        public var menuBarReadoutSize: CGFloat
        public var menuBarReadoutWeight: NSFont.Weight
        public var labelTracking: CGFloat
        public var displayTracking: CGFloat
        public var heroTracking: CGFloat
        public var microTracking: CGFloat
        /// Labels, chips and state words are drawn in this case; the strings never change.
        public var labelCase: Text.Case?
    }

    public struct Shape: Sendable {
        public var radiusPanel: CGFloat
        public var radiusCard: CGFloat
        public var radiusControl: CGFloat
        public var radiusChip: CGFloat
        public var radiusKeycap: CGFloat
        public var radiusIsland: CGFloat
        public var hairline: CGFloat
        public var dataStroke: CGFloat
        public var gaugeStroke: CGFloat
        public var grid: CGFloat
        public var cardPadding: CGFloat
        public var cardGap: CGFloat
        public var panelMargin: CGFloat
        public var focusRing: CGFloat
        public var bracket: CGFloat          // 0: corner brackets are not drawn
        public var bracketInset: CGFloat
        public var statusLineHeight: CGFloat
        public var backgroundGrid: CGFloat   // 0: no page grid
    }

    public struct Texture: Sendable {
        public var glowRadius: CGFloat       // 0: no glow
        public var glowOpacity: Double
        public var panelBackgroundOpacity: Double
        public var panelBackgroundOpacityDark: Double
        public var gridOpacity: Double
        public var scanlineOpacity: Double
        public var scanlineSpacing: CGFloat
        public var chartFillOpacity: Double
        public var shadowRadius: CGFloat
        public var shadowY: CGFloat
        public var shadowOpacity: Double
        public var shadowOpacityDark: Double
    }

    public struct Motion: Sendable {
        public var snap: Animation           // "settle"
        public var island: Animation
        public var value: Animation
        public var sweep: Animation          // "tide"
        public var fade: Animation
        public var bootStagger: Double       // "stagger"
        public var bootStaggerCap: Double
        public var pulseCount: Int
        public var appear: Animation         // "surface"
        public var leave: Animation          // "sink"
        public var ripple: Animation
        public var rippleGap: Double
        public var rippleScale: CGFloat      // outer radius, in multiples of the origin's
        public var rippleOpacity: Double
        public var surfaceScale: CGFloat     // a panel appearing starts at this scale
        public var surfaceBlur: CGFloat      // ... and this blur
        public var breath: BreathGroup
        public var breathWorking: BreathGroup
        public var breathWaiting: BreathGroup
        public var breathLow: Double         // opacity at the bottom of a breath
    }

    /// Haptics and sound (BRAND.md 10.6). Sound is synthesised in code; nothing ships as audio.
    public struct Feedback: Sendable {
        public var soundPeakDBFS: Double
        public var dropHz: Double
        public var dropPartialDB: Double
        public var dropDecay: Double
        public var settleHz: [Double]
        public var settleDecay: Double
        public var surfaceCentreHz: Double
        public var surfaceQ: Double
    }

    public var palette: Palette
    public var darkPalette: Palette
    public var typography: Typography
    public var shape: Shape
    public var texture: Texture
    public var motion: Motion
    public var feedback: Feedback

    /// Deprecated bridge (UI-PRD 3.10): the legacy tokens now forward to the active Lumen theme
    /// (`ThemeRegistry.active`), so every surface still drawing `HUD*` re-skins with Lumen.
    /// The mapping is `HUDTheme.lumen(_:)` in `HUDLumenBridge.swift`. Deleted in P10.
    public static var current: HUDTheme { activeLumen }

    /// The retired "calm pond" values (BRAND.md sections 9 and 10), kept for reference only;
    /// nothing reads them.
    public static let qalm = HUDTheme(
        palette: Palette(
            void: 0x000000, canvas: 0xF2F5F3, panel: 0xF8FAF9, raised: 0xFFFFFF, inset: 0xE9EEEB,
            hairline: 0xDCE4E0, lineStrong: 0xB4C3BD,
            textPrimary: 0x1D2826, textSecondary: 0x485753, textTertiary: 0x5E6D68,
            accent: 0x2C6E63, brand: 0x559286, dusk: 0x5F5B91, caution: 0x855A0B, muted: 0x6B6A5F,
            normal: 0x2F7150, warning: 0xA8443A,
            hcLine: 0x5E6D68, hcTextSecondary: 0x33413E),
        darkPalette: Palette(
            void: 0x000000, canvas: 0x0E1615, panel: 0x141D1C, raised: 0x1B2725, inset: 0x0A100F,
            hairline: 0x22302D, lineStrong: 0x3A4C48,
            textPrimary: 0xE6EEEB, textSecondary: 0xA8B8B3, textTertiary: 0x82948E,
            accent: 0x8CC7BA, brand: 0x7FB5A9, dusk: 0xABA7DA, caution: 0xDDB069, muted: 0xBDB5A2,
            normal: 0x86C9A1, warning: 0xE79385,
            hcLine: 0x82948E, hcTextSecondary: 0xCBD7D3),
        typography: Typography(
            display: .system(size: 34, weight: .light, design: .rounded),
            hero: .system(size: 30, weight: .regular, design: .rounded),
            title: .system(size: 15, weight: .semibold, design: .rounded),
            value: .system(size: 15, weight: .medium, design: .monospaced),
            body: .system(size: 13, weight: .regular, design: .monospaced),
            label: .system(size: 11, weight: .medium, design: .rounded),
            micro: .system(size: 9, weight: .medium, design: .monospaced),
            prose: .system(size: 13, weight: .regular, design: .default),
            keycap: .system(size: 12, weight: .semibold, design: .rounded),
            menuBarReadoutSize: 11, menuBarReadoutWeight: .medium,
            labelTracking: 0.3, displayTracking: -0.4, heroTracking: -0.3, microTracking: 0.2,
            labelCase: .lowercase),
        shape: Shape(
            radiusPanel: 18, radiusCard: 12, radiusControl: 8, radiusChip: 999, radiusKeycap: 6, radiusIsland: 24,
            hairline: 1, dataStroke: 1.5, gaugeStroke: 3, grid: 4, cardPadding: 16, cardGap: 12,
            panelMargin: 16, focusRing: 2, bracket: 0, bracketInset: 0, statusLineHeight: 22, backgroundGrid: 0),
        texture: Texture(
            glowRadius: 0, glowOpacity: 0, panelBackgroundOpacity: 0.72, panelBackgroundOpacityDark: 0.78,
            gridOpacity: 0, scanlineOpacity: 0, scanlineSpacing: 3, chartFillOpacity: 0.12,
            shadowRadius: 32, shadowY: 8, shadowOpacity: 0.18, shadowOpacityDark: 0.40),
        motion: Motion(
            snap: .spring(response: 0.36, dampingFraction: 0.92),
            island: .spring(response: 0.50, dampingFraction: 0.88),
            value: .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.24),
            sweep: .timingCurve(0.37, 0, 0.23, 1, duration: 0.9),
            fade: .easeOut(duration: 0.16),
            bootStagger: 0.024, bootStaggerCap: 0.2, pulseCount: 2,
            appear: .timingCurve(0.16, 1, 0.3, 1, duration: 0.32),
            leave: .timingCurve(0.4, 0, 1, 1, duration: 0.18),
            ripple: .timingCurve(0.25, 0.6, 0.3, 1, duration: 0.9),
            rippleGap: 0.18, rippleScale: 2.6, rippleOpacity: 0.5,
            surfaceScale: 0.985, surfaceBlur: 6,
            breath: BreathGroup(cycle: 10, inhale: 0.4, count: 6, decay: 0.8),
            breathWorking: BreathGroup(cycle: 8, inhale: 0.4, count: 6, decay: 0.8),
            breathWaiting: BreathGroup(cycle: 6, inhale: 0.4, count: 6, decay: 0.8),
            breathLow: 0.72),
        feedback: Feedback(
            soundPeakDBFS: -24, dropHz: 660, dropPartialDB: -12, dropDecay: 0.18,
            settleHz: [440, 660], settleDecay: 0.32, surfaceCentreHz: 1200, surfaceQ: 0.7))
}
