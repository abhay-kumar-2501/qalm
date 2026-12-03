import SwiftUI
import Testing
@testable import QalmCore

/// UI-PRD 3.7.2 rules 5 and 6, and 7.1: under Reduce Motion every token resolves to `fade` and
/// there is no spark, stagger, numeric roll or scale; gauges jump. Low Power Mode skips `level`
/// and `stagger`. One resolver: `QMotion.resolved`.
@Suite struct ReduceMotionTests {
    let reduced = QRendering(reduceMotion: true)
    let lowPower = QRendering(lowPower: true)

    @Test func everyTokenBecomesFade() {
        for token in QMotion.Token.allCases where token != .level && token != .stagger {
            #expect(QMotion.resolved(token, rendering: reduced) == QMotion.fade(), "\(token)")
        }
        #expect(QMotion.resolved(.level, rendering: reduced) == QMotion.fade())
        #expect(QMotion.resolved(.stagger, rendering: reduced) == QMotion.fade())
        let theme = ResolvedTheme(theme: ThemeRegistry.ion, scheme: .dark, rendering: reduced)
        for token in QMotion.Token.allCases {
            #expect(theme.animation(token) == QMotion.fade(), "\(token) via theme")
        }
    }

    @Test func noSparkStaggerRollOrScale() {
        #expect(!QMotion.allowsSpark(reduced) && !QMotion.allowsNumericRoll(reduced) && !QMotion.allowsLevelMotion(reduced))
        #expect(QMotion.pressScale(reduced) == 1 && QMotion.surfaceInScale(reduced) == 1)
        #expect(QMotion.staggerDelay(5, reduced) == 0)
    }

    @Test func standardTokens() {
        let s = QRendering.standard
        #expect(QMotion.resolved(.select, rendering: s) == .spring(response: 0.22, dampingFraction: 0.86))
        #expect(QMotion.resolved(.settle, rendering: s) == .spring(response: 0.32, dampingFraction: 0.86))
        #expect(QMotion.resolved(.glide, rendering: s) == .spring(response: 0.18, dampingFraction: 0.90))
        #expect(QMotion.resolved(.value, rendering: s) == .snappy(duration: 0.24))
        #expect(QMotion.resolved(.level, rendering: s) == .easeInOut(duration: 0.9))
        #expect(QMotion.fade() == .easeOut(duration: 0.12))
        #expect(QMotion.allowsSpark(s) && QMotion.allowsNumericRoll(s) && QMotion.allowsLevelMotion(s))
        #expect(QMotion.pressScale(s) == 0.97 && QMotion.surfaceInScale(s) == 0.985)
        #expect(QMotion.staggerDelay(0, s) == 0)
        #expect(abs(QMotion.staggerDelay(3, s) - 0.06) < 1e-9)
        #expect(QMotion.staggerDelay(50, s) == 0.12)
    }

    @Test func lowPowerSkipsLevelAndStagger() {
        #expect(QMotion.resolved(.level, rendering: lowPower) == nil)
        #expect(QMotion.resolved(.stagger, rendering: lowPower) == nil)
        #expect(QMotion.resolved(.select, rendering: lowPower) != nil)
        #expect(!QMotion.allowsLevelMotion(lowPower))
        #expect(QMotion.staggerDelay(3, lowPower) == 0)
    }

    /// Ported from `HUDTokenTests`: the legacy resolver still turns everything into fade.
    @Test func legacyResolversFollow() {
        let a11y = HUDAccessibility(reduceMotion: true)
        for kind in HUDMotion.Kind.allCases {
            #expect(HUDMotion.resolved(kind, for: a11y) == HUDMotion.fade)
        }
        #expect(HUDMotion.fade == QMotion.fade())
        #expect(NativeMotion.resolved(NativeMotion.select, reduceMotion: true) == QMotion.fade())
    }
}

/// UI-PRD 3.5 and 7.1: the single `opaque` switch and the Increase Contrast substitutions.
@Suite struct QRenderingTests {
    @Test func opaqueSwitch() {
        #expect(!QRendering.standard.opaque)
        #expect(QRendering(reduceTransparency: true).opaque)
        #expect(QRendering(increaseContrast: true).opaque)
    }

    @Test func increaseContrastSubstitutions() {
        let ic = QRendering(increaseContrast: true)
        #expect(ic.drawsLineEdges && ic.promotesTertiary && !ic.showsChartFills)
        let theme = ResolvedTheme(theme: ThemeRegistry.ion, scheme: .dark, rendering: ic)
        let p = ThemeRegistry.ion.dark
        #expect(theme.hex(.textTertiary) == p.textSecondary)
        #expect(theme.hex(.body) == p.base && theme.opacity(.body) == 1)
        #expect(theme.hex(.plate) == p.plateSolid && theme.opacity(.plate) == 1)
        #expect(theme.focusRingWidth == 3)
        #expect(ResolvedTheme(theme: ThemeRegistry.ion, scheme: .dark).focusRingWidth == 2)
    }

    @Test func glowOnlyInDarkAndNeverWhenOpaque() {
        #expect(QRendering.standard.showsGlow(.dark) && !QRendering.standard.showsGlow(.light))
        #expect(!QRendering(reduceTransparency: true).showsGlow(.dark))
        #expect(!QRendering(increaseContrast: true).showsGlow(.dark))
        let lit = ResolvedTheme(theme: ThemeRegistry.ion, scheme: .dark)
        #expect(QElevation.glow(lit) != nil && lit.opacity(.glow) == 0.5)
        #expect(QElevation.glow(lit.with(scheme: .light)) == nil)
        #expect(QElevation.glow(lit.with(rendering: QRendering(reduceTransparency: true))) == nil)
    }

    @Test func standardSurfacesAreTranslucent() {
        let d = ResolvedTheme(theme: ThemeRegistry.ion, scheme: .dark)
        let l = ResolvedTheme(theme: ThemeRegistry.ion, scheme: .light)
        #expect(d.opacity(.body) == 0.80 && l.opacity(.body) == 0.86)
        #expect(d.hex(.plate) == ThemeRegistry.ion.dark.base && d.opacity(.plate) == 0.5)
        #expect(l.hex(.plate) == 0xFFFFFF && l.opacity(.plate) == 0.55)
        #expect(d.opacity(.selection) == 0.30 && l.opacity(.selection) == 0.14)
        #expect(d.opacity(.hover) == 0.06 && d.opacity(.cautionWash) == 0.14)
        #expect(d.opacity(.lensScrim) == 0.84 && l.opacity(.lensScrim) == 0.86)
    }

    @Test func fromLegacyFlags() {
        let r = QRendering(HUDAccessibility(reduceMotion: true, increaseContrast: true), lowPower: true)
        #expect(r.reduceMotion && r.increaseContrast && !r.reduceTransparency && r.lowPower)
    }
}
