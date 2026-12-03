import AppKit
import SwiftUI

// Legacy bridge (UI-PRD 3.10, P1): every HUD token forwards to a Lumen token. `HUDTheme.current`
// is built from the active Lumen theme by the table below, so `HUDColor`, `HUDFont`, `HUDMetrics`
// and `HUDMotion` keep their names and re-skin. `ThemeBridgeTests` checks each row. Deleted in P10.
//
// HUD role          -> Lumen token
// void              -> #000000 (the Island body, UI-PRD 3.2.3)
// canvas, panel     -> base
// raised            -> plateSolid
// inset             -> well
// hairline          -> hairline composited on base (opaque, as HUD drew it)
// lineStrong        -> line
// text*             -> text*
// accent            -> accent (text-safe accent)
// brand             -> accentGraphic (graphics, 3:1)
// dusk, muted       -> series2, series3
// normal/caution/warning -> normal/caution/warning
// hcLine            -> textTertiary (HUD drew it as text, so it must reach 4.5:1)
// hcTextSecondary   -> textSecondary (Lumen keeps secondary under Increase Contrast)

public extension HUDTheme {
    private static let bridged: [String: HUDTheme] = Dictionary(
        uniqueKeysWithValues: ThemeRegistry.builtIn.map { ($0.id, makeLumen($0)) })

    /// The HUD token set that forwards to a Lumen theme.
    static func lumen(_ theme: QalmTheme) -> HUDTheme {
        if let cached = bridged[theme.id], ThemeRegistry.theme(id: theme.id) == theme { return cached }
        return makeLumen(theme)
    }

    /// The bridged set for the active theme (cached per built-in theme; read on every token access).
    internal static var activeLumen: HUDTheme {
        bridged[ThemeRegistry.activeThemeID] ?? makeLumen(ThemeRegistry.active)
    }

    private static func makeLumen(_ theme: QalmTheme) -> HUDTheme {
        let legacy = HUDTheme.qalm
        let t = theme.type
        let s = theme.shape
        let m = theme.motion
        let light = ResolvedTheme(theme: theme, scheme: .light)
        let dark = ResolvedTheme(theme: theme, scheme: .dark)
        func font(_ token: QFont.Token) -> Font { QFont.font(t.spec(token)) }
        func anim(_ token: QMotion.Token) -> Animation { QMotion.resolved(token, table: m) ?? QMotion.fade(m) }
        return HUDTheme(
            palette: palette(light),
            darkPalette: palette(dark),
            typography: Typography(
                display: font(.display),
                hero: font(.numeralL),
                title: font(.title),
                value: font(.value),
                body: font(.data),
                label: font(.label),
                micro: font(.micro),
                prose: font(.body),
                keycap: font(.keycap),
                menuBarReadoutSize: CGFloat(t.spec(.menuBar).size),
                menuBarReadoutWeight: QFont.appKitWeight(t.spec(.menuBar).weight),
                labelTracking: CGFloat(t.spec(.label).tracking),
                displayTracking: CGFloat(t.spec(.display).tracking),
                heroTracking: CGFloat(t.spec(.numeralL).tracking),
                microTracking: CGFloat(t.spec(.micro).tracking),
                labelCase: light.labelCase),
            shape: Shape(
                radiusPanel: CGFloat(s.frame), radiusCard: CGFloat(s.plate), radiusControl: CGFloat(s.control),
                radiusChip: QRadius.chip, radiusKeycap: CGFloat(s.keycap),
                radiusIsland: legacy.shape.radiusIsland,   // hardware-matched, unchanged (UI-PRD 3.4)
                hairline: CGFloat(s.hairline), dataStroke: CGFloat(s.dataStroke), gaugeStroke: CGFloat(s.gaugeStroke),
                grid: QSpace.s2, cardPadding: CGFloat(s.platePadding), cardGap: CGFloat(s.plateGap),
                panelMargin: CGFloat(s.bodyPadding), focusRing: CGFloat(s.focusRing),
                bracket: 0, bracketInset: 0, statusLineHeight: legacy.shape.statusLineHeight, backgroundGrid: 0),
            texture: Texture(
                glowRadius: 0, glowOpacity: 0,
                panelBackgroundOpacity: light.palette.bodyOpacity, panelBackgroundOpacityDark: dark.palette.bodyOpacity,
                gridOpacity: 0, scanlineOpacity: 0, scanlineSpacing: legacy.texture.scanlineSpacing,
                chartFillOpacity: 0.16,
                shadowRadius: QElevation.e2(.light).radius, shadowY: QElevation.e2(.light).y,
                shadowOpacity: QElevation.e2(.light).opacity, shadowOpacityDark: QElevation.e2(.dark).opacity),
            motion: Motion(
                snap: anim(.settle),
                island: anim(.morphOpen),
                value: anim(.value),
                sweep: anim(.level),
                fade: QMotion.fade(m),
                bootStagger: m.staggerStep, bootStaggerCap: m.staggerCap,
                pulseCount: legacy.motion.pulseCount,
                appear: anim(.surfaceIn),
                leave: anim(.surfaceOut),
                ripple: anim(.spark),
                rippleGap: legacy.motion.rippleGap, rippleScale: legacy.motion.rippleScale,
                rippleOpacity: legacy.motion.rippleOpacity,
                surfaceScale: CGFloat(m.surfaceInScale), surfaceBlur: 0,
                // Retired in Lumen (UI-PRD 3.7.4); finite groups kept for the Island until P4d.
                breath: legacy.motion.breath, breathWorking: legacy.motion.breathWorking,
                breathWaiting: legacy.motion.breathWaiting, breathLow: legacy.motion.breathLow),
            feedback: legacy.feedback)
    }

    private static func palette(_ r: ResolvedTheme) -> Palette {
        let p = r.palette
        return Palette(
            void: 0x000000, canvas: p.base, panel: p.base, raised: p.plateSolid, inset: p.well,
            hairline: QContrast.composite(p.hairline, opacity: p.hairlineOpacity, over: p.base),
            lineStrong: p.line,
            textPrimary: p.textPrimary, textSecondary: p.textSecondary, textTertiary: p.textTertiary,
            accent: p.accent, brand: r.accentGraphic, dusk: p.series2, caution: p.caution, muted: p.series3,
            normal: p.normal, warning: p.warning,
            hcLine: p.textTertiary, hcTextSecondary: p.textSecondary)
    }
}

/// Bridge helpers for the native-look modifiers: AppKit-backed colours that follow the window's
/// appearance and the active Lumen theme at draw time.
enum LumenBridge {
    static func color(_ role: QColorRole) -> Color { Color(nsColor: nsColor(role)) }

    static func nsColor(_ role: QColorRole) -> NSColor {
        ResolvedTheme.dynamicNSColor(role, theme: { ThemeRegistry.active })
    }

    static func state(_ state: MetricState) -> QColorRole { QColor.state(state).role }
}
