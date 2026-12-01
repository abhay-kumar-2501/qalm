import SwiftUI

/// Every visual VALUE of the design system in one place: palette, type, shape, texture and motion.
///
/// The token namespaces (`HUDHex`, `HUDColor`, `HUDFont`, `HUDMetrics`, `HUDMotion`) and every
/// component read from `HUDTheme.current`, so a restyle is an edit to this file alone. The values
/// below are the spec's section 5 starting point and are **provisional**: the visual direction is
/// being revisited (calmer, quieter, still richly detailed). The structure (token names,
/// component APIs, accessibility handling) is what is frozen; the values are not.
public struct HUDTheme: Sendable {
    public struct Palette: Sendable {
        // Surfaces
        public var void: UInt32
        public var panel: UInt32
        public var raised: UInt32
        public var inset: UInt32
        // Lines
        public var hairline: UInt32
        public var lineStrong: UInt32
        // Text
        public var textPrimary: UInt32
        public var textSecondary: UInt32
        public var textTertiary: UInt32
        // Accents and series
        public var accent: UInt32          // live data, selection, series 1
        public var caution: UInt32         // caution, series 2
        public var muted: UInt32           // series 3
        // States
        public var normal: UInt32
        public var warning: UInt32
        // Increase Contrast substitutions
        public var hcLine: UInt32
        public var hcTextSecondary: UInt32
    }

    public struct Typography: Sendable {
        public var hero: Font
        public var value: Font
        public var body: Font
        public var label: Font
        public var micro: Font
        public var prose: Font
        public var keycap: Font
        public var labelTracking: CGFloat
    }

    public struct Shape: Sendable {
        public var radiusPanel: CGFloat
        public var radiusCard: CGFloat
        public var radiusChip: CGFloat
        public var radiusKeycap: CGFloat
        public var radiusIsland: CGFloat
        public var hairline: CGFloat
        public var dataStroke: CGFloat
        public var gaugeStroke: CGFloat
        public var grid: CGFloat
        public var cardPadding: CGFloat
        public var bracket: CGFloat
        public var bracketInset: CGFloat
        public var statusLineHeight: CGFloat
        public var backgroundGrid: CGFloat
    }

    public struct Texture: Sendable {
        public var glowRadius: CGFloat
        public var glowOpacity: Double
        public var panelBackgroundOpacity: Double
        public var gridOpacity: Double
        public var scanlineOpacity: Double
        public var scanlineSpacing: CGFloat
    }

    public struct Motion: Sendable {
        public var snap: Animation
        public var island: Animation
        public var value: Animation
        public var sweep: Animation
        public var fade: Animation
        public var bootStagger: Double
        public var bootStaggerCap: Double
        public var pulseCount: Int
    }

    public var palette: Palette
    public var typography: Typography
    public var shape: Shape
    public var texture: Texture
    public var motion: Motion

    /// The theme the whole app uses. Change the values here (or point it at another theme) to
    /// restyle every surface; nothing else defines visual values.
    public static let current = HUDTheme.provisional

    /// Spec section 5 values, kept as the starting point while the new direction is designed.
    public static let provisional = HUDTheme(
        palette: Palette(
            void: 0x000000, panel: 0x0B0F14, raised: 0x131A23, inset: 0x070A0E,
            hairline: 0x1E2A38, lineStrong: 0x35495F,
            textPrimary: 0xE6F1FF, textSecondary: 0x9DB0C4, textTertiary: 0x74889F,
            accent: 0x22D3EE, caution: 0xF59E0B, muted: 0x7FA8C9,
            normal: 0x34D399, warning: 0xFB7185,
            hcLine: 0x6B89A8, hcTextSecondary: 0xC9D6E3),
        typography: Typography(
            hero: .system(size: 30, weight: .medium, design: .monospaced),
            value: .system(size: 15, weight: .medium, design: .monospaced),
            body: .system(size: 13, weight: .regular, design: .monospaced),
            label: .system(size: 10, weight: .semibold, design: .monospaced),
            micro: .system(size: 9, weight: .medium, design: .monospaced),
            prose: .system(size: 13, weight: .regular, design: .default),
            keycap: .system(size: 12, weight: .semibold, design: .rounded),
            labelTracking: 0.8),
        shape: Shape(
            radiusPanel: 10, radiusCard: 6, radiusChip: 3, radiusKeycap: 5, radiusIsland: 22,
            hairline: 1, dataStroke: 2, gaugeStroke: 1.5, grid: 8, cardPadding: 12,
            bracket: 10, bracketInset: 6, statusLineHeight: 22, backgroundGrid: 24),
        texture: Texture(
            glowRadius: 6, glowOpacity: 0.45, panelBackgroundOpacity: 0.88,
            gridOpacity: 0.35, scanlineOpacity: 0.025, scanlineSpacing: 3),
        motion: Motion(
            snap: .spring(response: 0.28, dampingFraction: 0.86),
            island: .spring(response: 0.42, dampingFraction: 0.78),
            value: .linear(duration: 0.12),
            sweep: .easeOut(duration: 0.35),
            fade: .easeOut(duration: 0.12),
            bootStagger: 0.02, bootStaggerCap: 0.2, pulseCount: 2))
}
