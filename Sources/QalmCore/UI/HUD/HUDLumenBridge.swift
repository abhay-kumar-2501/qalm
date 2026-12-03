import AppKit
import SwiftUI
import Synchronization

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

/// A bridged HUD token set behind a reference, so token accessors read one field without
/// copying the whole `HUDTheme` struct.
final class HUDThemeBox: Sendable {
    let theme: HUDTheme
    init(_ theme: HUDTheme) { self.theme = theme }
}

public extension HUDTheme {
    private struct BridgeKey: Hashable {
        let themeID: String
        let accentDark: UInt32
        let accentLight: UInt32
    }
    private static let bridged = Mutex<[BridgeKey: HUDThemeBox]>([:])

    /// The HUD token set that forwards to a Lumen theme, with the default (blue) accent for
    /// `system`. Tests and renders use this; the app reads `activeBox`.
    static func lumen(_ theme: QalmTheme) -> HUDTheme { makeLumen(theme, accentDark: nil, accentLight: nil) }

    /// The bridged set for the active theme and the live accent. Cached by (theme id, accent),
    /// so the accent agrees with every other path and a token access costs a dictionary lookup.
    internal static var activeBox: HUDThemeBox {
        let theme = ThemeRegistry.active
        let system = theme.dark.accentSource == .system || theme.light.accentSource == .system
        let key = BridgeKey(themeID: theme.id,
                            accentDark: system ? QSystemAccent.live(.dark) : 0,
                            accentLight: system ? QSystemAccent.live(.light) : 0)
        if let hit = bridged.withLock({ $0[key] }) { return hit }
        let box = HUDThemeBox(makeLumen(theme, accentDark: system ? key.accentDark : nil,
                                        accentLight: system ? key.accentLight : nil))
        bridged.withLock { c in
            if c.count >= 16 { c.removeAll(keepingCapacity: true) }
            c[key] = box
        }
        return box
    }

    internal static var activeLumen: HUDTheme { activeBox.theme }

    private static func makeLumen(_ theme: QalmTheme, accentDark: UInt32?, accentLight: UInt32?) -> HUDTheme {
        let legacy = HUDTheme.qalm
        let t = theme.type
        let s = theme.shape
        let m = theme.motion
        let light = ResolvedTheme(theme: theme, scheme: .light, systemAccent: accentLight)
        let dark = ResolvedTheme(theme: theme, scheme: .dark, systemAccent: accentDark)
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
/// appearance, the active Lumen theme and the live accent at draw time (resolved themes are
/// cached per theme, scheme and accent).
enum LumenBridge {
    static func color(_ role: QColorRole) -> Color { Color(nsColor: nsColor(role)) }

    static func nsColor(_ role: QColorRole) -> NSColor {
        ResolvedTheme.dynamicNSColor(role, theme: { ThemeRegistry.active })
    }

    /// The active theme resolved for `scheme` with the live accent (cached).
    static func resolved(_ scheme: QScheme) -> ResolvedTheme { ResolvedTheme.cached(ThemeRegistry.active, scheme: scheme) }

    static func state(_ state: MetricState) -> QColorRole { QColor.state(state).role }

    /// A state colour read straight from the active palette (authored, opaque; no resolution).
    static func stateNSColor(_ state: MetricState) -> NSColor {
        NSColor(name: nil) { appearance in
            let p = ThemeRegistry.active.palette(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light)
            switch state {
            case .normal: return NSColor.q(p.normal)
            case .caution: return NSColor.q(p.caution)
            case .warning: return NSColor.q(p.warning)
            }
        }
    }
}
