import AppKit
import SwiftUI
import Testing
@testable import QalmCore

/// UI-PRD 3.10 and 8.3: every legacy token (`HUDColor`, `HUDFont`, `HUDMetrics`, `HUDMotion`,
/// `NativeMetrics`, `NativeType`, `NativeMotion`) forwards to a Lumen token, so every surface
/// that still draws with them re-skins. The tests never change `ThemeRegistry.active` (other
/// suites run in parallel and read it); they check the bridge built for each theme instead.
@Suite struct ThemeBridgeTests {
    @Test func currentIsTheBridgeOfTheActiveTheme() {
        #expect(HUDTheme.current.palette == HUDTheme.lumen(ThemeRegistry.active).palette)
        #expect(HUDTheme.current.darkPalette == HUDTheme.lumen(ThemeRegistry.active).darkPalette)
        #expect(ThemeRegistry.active.id == ThemeRegistry.defaultID)
    }

    @Test func hudPaletteForwardsToLumen() {
        for theme in ThemeRegistry.builtIn {
            let hud = HUDTheme.lumen(theme)
            for scheme in QScheme.allCases {
                let r = ResolvedTheme(theme: theme, scheme: scheme)
                let p = r.palette
                let h = scheme == .dark ? hud.darkPalette : hud.palette
                let tag = "\(theme.id) \(scheme)"
                #expect(h.void == 0x000000, "\(tag) void")
                #expect(h.canvas == p.base && h.panel == p.base, "\(tag) canvas/panel")
                #expect(h.raised == p.plateSolid && h.inset == p.well, "\(tag) raised/inset")
                #expect(h.hairline == QContrast.composite(p.hairline, opacity: p.hairlineOpacity, over: p.base), "\(tag) hairline")
                #expect(h.lineStrong == p.line, "\(tag) lineStrong")
                #expect(h.textPrimary == p.textPrimary && h.textSecondary == p.textSecondary
                        && h.textTertiary == p.textTertiary, "\(tag) text")
                #expect(h.accent == r.hex(.accent) && h.brand == r.hex(.accentGraphic), "\(tag) accent/brand")
                #expect(h.dusk == p.series2 && h.muted == p.series3, "\(tag) series")
                #expect(h.normal == p.normal && h.caution == p.caution && h.warning == p.warning, "\(tag) states")
                #expect(h.hcLine == p.textTertiary && h.hcTextSecondary == p.textSecondary, "\(tag) hc")
            }
        }
    }

    @Test func hudColoursResolveToLumenPerAppearance() {
        let theme = ThemeRegistry.active
        for scheme in QScheme.allCases {
            let r = ResolvedTheme(theme: theme, scheme: scheme)
            let dark = scheme == .dark
            #expect(hex(HUDColor.textPrimary, dark: dark) == r.hex(.textPrimary))
            #expect(hex(HUDColor.accent, dark: dark) == r.hex(.accent))
            #expect(hex(HUDColor.raised, dark: dark) == r.hex(.plateSolid))
            #expect(hex(HUDTint.caution.color, dark: dark) == r.hex(.caution))
            #expect(HUDTint.warning.hex == ResolvedTheme(theme: theme, scheme: .light).hex(.warning))
        }
    }

    @Test func hudTypeShapeAndMotionForward() {
        let t = QalmTheme.TypeTable.standard
        #expect(HUDFont.title == QFont.font(t.spec(.title)))
        #expect(HUDFont.hero == QFont.font(t.spec(.numeralL)))
        #expect(HUDFont.label == QFont.font(t.spec(.label)))
        #expect(HUDFont.micro == QFont.font(t.spec(.micro)))
        #expect(HUDFont.prose == QFont.font(t.spec(.body)))
        #expect(HUDFont.body == QFont.font(t.spec(.data)))
        #expect(HUDFont.menuBarReadout.pointSize == CGFloat(t.spec(.menuBar).size))
        #expect(HUDFont.labelTracking == CGFloat(t.spec(.label).tracking))
        #expect(HUDFont.labelCase == nil)   // Lumen draws labels as written (UI-PRD 3.3)

        #expect(HUDMetrics.radiusPanel == QRadius.frame && HUDMetrics.radiusCard == QRadius.plate)
        #expect(HUDMetrics.radiusControl == QRadius.control && HUDMetrics.radiusKeycap == QRadius.keycap)
        #expect(HUDMetrics.gaugeStroke == QStroke.gauge && HUDMetrics.dataStroke == QStroke.data)
        #expect(HUDMetrics.cardPadding == QSpace.platePadding && HUDMetrics.cardGap == QSpace.plateGap)
        #expect(HUDMetrics.panelMargin == QSpace.bodyPadding && HUDMetrics.grid == QSpace.s2)
        #expect(HUDMetrics.panelBackgroundOpacity == 0.86 && HUDMetrics.panelBackgroundOpacityDark == 0.80)
        #expect(HUDMetrics.shadowOpacityDark == QElevation.e2(.dark).opacity)

        let m = QalmTheme.MotionTable.standard
        #expect(HUDMotion.snap == QMotion.resolved(.settle, table: m))
        #expect(HUDMotion.island == QMotion.resolved(.morphOpen, table: m))
        #expect(HUDMotion.value == QMotion.resolved(.value, table: m))
        #expect(HUDMotion.sweep == QMotion.resolved(.level, table: m))
        #expect(HUDMotion.appear == QMotion.resolved(.surfaceIn, table: m))
        #expect(HUDMotion.leave == QMotion.resolved(.surfaceOut, table: m))
        #expect(HUDMotion.fade == QMotion.fade(m))
        #expect(HUDMotion.bootStagger == m.staggerStep && HUDMotion.bootStaggerCap == m.staggerCap)
    }

    @Test func nativeTokensForward() {
        #expect(NativeMetrics.panelCornerRadius == QRadius.frame)
        #expect(NativeMetrics.cardCornerRadius == QRadius.plate)
        #expect(NativeMetrics.rowCornerRadius == QRadius.control)
        #expect(NativeMetrics.padding == QSpace.bodyPadding && NativeMetrics.spacing == QSpace.plateGap)
        #expect(NativeKitMetrics.commandBarCornerRadius == QRadius.frame)
        #expect(NativeKitMetrics.listRowCornerRadius == QRadius.control)
        #expect(NativeKitMetrics.tileCornerRadius == QRadius.control)

        #expect(NativeType.field == QFont.standard(.field))
        #expect(NativeType.hero == QFont.standard(.numeralL))
        #expect(NativeType.rowTitle == QFont.standard(.rowTitle))
        #expect(NativeType.sectionHeader == QFont.standard(.label))
        #expect(NativeType.code == QFont.standard(.code))
        #expect(NativeType.keyHint == QFont.standard(.keycap))

        #expect(NativeMotion.select == QMotion.resolved(.select))
        #expect(NativeMotion.settle == QMotion.resolved(.settle))
        #expect(NativeMotion.press == QMotion.resolved(.press))
        #expect(NativeMotion.fade == QMotion.fade())
        #expect(NativeMotion.panelInDuration == 0.12 && NativeMotion.panelOutDuration == 0.08)
        #expect(NativeMotion.panelInScale == 0.985 && NativeMotion.resizeDuration == 0.16)
        #expect(NativeMotion.resolved(NativeMotion.settle, reduceMotion: true) == QMotion.fade())
    }

    @Test func nativeStateColoursForwardToLumen() {
        let theme = ThemeRegistry.active
        for scheme in QScheme.allCases {
            let r = ResolvedTheme(theme: theme, scheme: scheme)
            let dark = scheme == .dark
            for state in [MetricState.normal, .caution, .warning] {
                #expect(hex(state.color, dark: dark) == r.hex(QColor.state(state).role), "\(state) \(scheme)")
                var ns: UInt32 = 0
                NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { ns = state.nsColor.qHex }
                #expect(ns == r.hex(QColor.state(state).role))
            }
            #expect(hex(HUDTint.accent.systemColor, dark: dark) == r.hex(.accentGraphic))
            #expect(hex(HUDTint.caution.systemColor, dark: dark) == r.hex(.caution))
        }
        // Primary and muted stay the system vibrant styles (they may sit on clear glass).
        #expect(HUDTint.primary.systemColor == .primary && HUDTint.muted.systemColor == .secondary)
    }

    /// A dynamic bridge colour follows the theme it is given and the appearance it is drawn in.
    @Test func dynamicColoursFollowThemeAndAppearance() {
        for theme in ThemeRegistry.builtIn {
            let color = ResolvedTheme.dynamicNSColor(.caution, theme: { theme })
            for scheme in QScheme.allCases {
                var got: UInt32 = 0
                NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { got = color.qHex }
                #expect(got == theme.palette(scheme).caution, "\(theme.id) \(scheme)")
            }
        }
    }

    /// Review fix 4: one accent source on every path.
    @Test func liveAccentStaysLiveAcrossVariants() {
        let system = ThemeRegistry.system
        let live = ResolvedTheme.live(system, scheme: .dark)
        #expect(live.accentIsLive && live.palette.accentFill == QSystemAccent.live(.dark))
        let light = live.with(scheme: .light)
        #expect(light.accentIsLive && light.palette.accentFill == QSystemAccent.live(.light))
        #expect(live.with(rendering: QRendering(increaseContrast: true)).palette.accentFill == QSystemAccent.live(.dark))
        // An injected accent (render kit, tests) is kept, not replaced by the live one.
        let yellow = ResolvedTheme(theme: system, scheme: .dark, systemAccent: 0xFFD60A)
        #expect(!yellow.accentIsLive && yellow.with(scheme: .light).palette.accentFill == 0xFFD60A)
        // The cache and the live resolver agree.
        for scheme in QScheme.allCases {
            #expect(ResolvedTheme.cached(system, scheme: scheme) == ResolvedTheme.live(system, scheme: scheme))
            #expect(ResolvedTheme.cached(ThemeRegistry.ion, scheme: scheme).palette == ThemeRegistry.ion.palette(scheme))
        }
        // The selection fill helper uses the same source as the row modifier.
        for dark in [false, true] {
            #expect(hex(NativeSelectionBackground.fill(dark: dark, increasedContrast: false), dark: dark)
                    == hex(ResolvedTheme.cached(ThemeRegistry.active, scheme: dark ? .dark : .light).color(.selection), dark: dark))
        }
    }

    /// A decoded theme that reuses a built-in id never reads the cached built-in colours.
    @Test func cacheChecksThePalette() {
        var impostor = ThemeRegistry.ion
        impostor.dark.caution = 0xFFAA00
        _ = ResolvedTheme.cached(ThemeRegistry.ion, scheme: .dark)
        #expect(ResolvedTheme.cached(impostor, scheme: .dark).hex(.caution) == 0xFFAA00)
    }

    /// Review fix 7: glyph and tint accents are the graphics accent; text keeps the text accent.
    @Test func tintAccentIsTheGraphicsAccent() {
        let hud = HUDTheme.current
        #expect(HUDTint.accent.hex == hud.palette.brand && HUDTint.accent.darkHex == hud.darkPalette.brand)
        #expect(HUDTheme.lumen(ThemeRegistry.system).darkPalette.brand
                == ResolvedTheme(theme: ThemeRegistry.system, scheme: .dark).hex(.accentGraphic))
        #expect(HUDHex.accent == ResolvedTheme(theme: ThemeRegistry.active, scheme: .light).hex(.accent))
    }

    @Test func hudFormatForwardsToQFormat() {
        #expect(HUDFormat.value(842_000, unit: .bytesPerSecond) == QFormat.value(842_000, unit: .bytesPerSecond))
        #expect(HUDFormat.thinSpace == QFormat.thinSpace && HUDFormat.figureSpace == QFormat.figureSpace)
        #expect(HUDFormat.duration(65) == QFormat.duration(65))
    }
}
