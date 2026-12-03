import AppKit
import Foundation
import SwiftUI
import Testing
@testable import QalmCore

@Suite struct HUDContrastTests {
    /// Spec 5.9 item 1: every text and state token on every surface token, in both palettes.
    @Test func everyTextTokenMeetsAAOnEverySurfaceInBothAppearances() {
        for dark in [false, true] {
            for surface in HUDHex.surfaces(dark: dark) {
                for text in HUDHex.texts(dark: dark) {
                    let ratio = HUDHex.contrast(text.hex, surface.hex)
                    #expect(ratio >= 4.5, "\(dark ? "dark" : "light") \(text.name) on \(surface.name): \(ratio)")
                }
            }
        }
    }

    /// The same rule for the bridge of every built-in Lumen theme, not only the active one.
    @Test func everyBridgedThemeMeetsAA() {
        for theme in ThemeRegistry.builtIn {
            let hud = HUDTheme.lumen(theme)
            for (dark, q) in [(false, hud.palette), (true, hud.darkPalette)] {
                var surfaces = [q.canvas, q.panel, q.raised, q.inset]
                if dark { surfaces.append(q.void) }
                let texts = [q.textPrimary, q.textSecondary, q.textTertiary, q.accent, q.dusk, q.caution,
                             q.muted, q.normal, q.warning, q.hcLine, q.hcTextSecondary]
                for s in surfaces {
                    for t in texts {
                        #expect(HUDHex.contrast(t, s) >= 4.5, "\(theme.id) \(dark) \(QHex.string(t)) on \(QHex.string(s))")
                    }
                    if s != q.void { #expect(HUDHex.contrast(q.brand, s) >= 3, "\(theme.id) brand") }
                }
            }
        }
    }

    /// `brand` (sage) is for the mark and large fills, never text: 3:1 is enough.
    @Test func brandMeetsGraphicContrast() {
        for dark in [false, true] {
            for surface in HUDHex.surfaces(dark: dark) where surface.name != "void" {
                let ratio = HUDHex.contrast(HUDHex.palette(dark: dark).brand, surface.hex)
                #expect(ratio >= 3, "\(dark ? "dark" : "light") brand on \(surface.name): \(ratio)")
            }
        }
    }

    @Test func filledButtonTextMeetsAA() {
        let light = HUDTheme.current.palette, dark = HUDTheme.current.darkPalette
        #expect(HUDHex.contrast(light.raised, light.accent) >= 4.5)
        #expect(HUDHex.contrast(dark.canvas, dark.accent) >= 4.5)
    }

    /// Ported: the published figures now belong to Lumen (`ThemeContrastTests.publishedIonRatios`);
    /// the bridge keeps HUD text on HUD surfaces at Lumen's values.
    @Test func bridgedRatiosMatchLumen() {
        let l = HUDTheme.current.palette, d = HUDTheme.current.darkPalette
        let theme = ThemeRegistry.active
        #expect(HUDHex.contrast(l.textPrimary, l.canvas) == QContrast.ratio(theme.light.textPrimary, theme.light.base))
        #expect(HUDHex.contrast(d.textTertiary, d.raised) == QContrast.ratio(theme.dark.textTertiary, theme.dark.plateSolid))
        #expect(HUDHex.contrast(0xFFFFFF, 0x000000) > 20.9)
    }

    @Test func bothPalettesAreDistinctAndTheIslandIsVoid() {
        #expect(HUDHex.palette(dark: false) != HUDHex.palette(dark: true))
        #expect(HUDHex.palette(dark: false).void == 0x000000 && HUDHex.palette(dark: true).void == 0x000000)
        // Bridge: panel forwards to Lumen `base`.
        #expect(HUDHex.panel == ThemeRegistry.active.light.base && HUDHex.palette(dark: true).panel == ThemeRegistry.active.dark.base)
    }

    @Test func stateGlyphsCarryStateWithoutColour() {
        #expect(MetricState.normal.glyph == nil)
        #expect(MetricState.caution.glyph == "▲")
        #expect(MetricState.warning.glyph == "✕")
        #expect(MetricState.caution.tint == .caution)
    }
}

@Suite struct HUDMotionTests {
    let reduced = HUDAccessibility(reduceMotion: true)

    /// Spec 5.9 item 3: with Reduce Motion no view runs a spring, a ripple or a breath.
    @Test func reduceMotionTurnsEverythingIntoFade() {
        for kind in HUDMotion.Kind.allCases {
            #expect(HUDMotion.resolved(kind, for: reduced) == HUDMotion.fade)
        }
        for kind in HUDMotion.BreathKind.allCases {
            #expect(HUDMotion.breath(kind, for: reduced).count == 0)
        }
        #expect(HUDMotion.bootDelay(row: 5, for: reduced) == 0)
        #expect(!HUDMotion.allowsDecorativeMotion(reduced))
        #expect(HUDMotion.pulseCount(for: reduced) == 0)
    }

    @Test func standardMotion() {
        #expect(HUDMotion.resolved(.snap, for: .standard) == HUDMotion.snap)
        #expect(HUDMotion.resolved(.island, for: .standard) == HUDMotion.island)
        #expect(HUDMotion.resolved(.sweep, for: .standard) == HUDMotion.sweep)
        #expect(HUDMotion.resolved(.appear, for: .standard) == HUDMotion.appear)
        #expect(HUDMotion.bootDelay(row: 0, for: .standard) == 0)
        #expect(abs(HUDMotion.bootDelay(row: 3, for: .standard) - 0.06) < 1e-9)   // Lumen stagger: 20 ms
        #expect(HUDMotion.bootDelay(row: 50, for: .standard) == HUDMotion.bootStaggerCap)
        #expect(HUDMotion.pulseCount(for: .standard) == 2)
    }

    /// Spec 5.9 item 10: a breath group is finite (at most six), shallower each cycle, and ends
    /// within a minute at the resting rate.
    @Test func breathGroupsAreFiniteAndSettle() {
        for kind in HUDMotion.BreathKind.allCases {
            let g = HUDMotion.breath(kind, for: .standard)
            #expect(g.count >= 1 && g.count <= 6)
            #expect(g.cycle >= 6)   // never faster than 10 breaths a minute
            #expect(g.amplitude(1) < g.amplitude(0))
        }
        #expect(HUDMotion.breath(.resting, for: .standard).duration <= 60)
        #expect(BreathGroup(cycle: 10, inhale: 0.4, count: 99, decay: 0.8).count == 6)
        let schedule = HUDMotion.breath(.resting, for: .standard).opacitySchedule(low: HUDMotion.breathLow)
        #expect(schedule.count == 12)
        #expect(abs(schedule.map(\.duration).reduce(0, +) - 60) < 1e-9)
        #expect(schedule.last?.value == 1)   // ends lit
        #expect(abs(schedule[0].value - 0.72) < 1e-9 && schedule[2].value > schedule[0].value)
    }
    // `noRepeatForeverAnywhere` is replaced by `MotionContractTests.noEndlessAnimationAnywhere`,
    // which scans all of `Sources/` (UI-PRD 8.1 B3).
}

@Suite struct HUDRenderingTests {
    @Test func cockpitTextureIsGone() {
        for r in [HUDRendering.standard, HUDRendering(accessibility: HUDAccessibility(increaseContrast: true))] {
            #expect(!r.showsGlow && !r.showsGrid && !r.showsScanlines)
        }
        #expect(HUDMetrics.glowOpacity == 0 && HUDMetrics.scanlineOpacity == 0 && HUDMetrics.bracket == 0
                && HUDMetrics.backgroundGrid == 0)
    }

    @Test func increaseContrastAndReduceTransparencyMakeAnOpaquePanel() {
        #expect(HUDRendering(accessibility: HUDAccessibility(increaseContrast: true)).opaqueBackground)
        #expect(HUDRendering(accessibility: HUDAccessibility(reduceTransparency: true)).opaqueBackground)
        #expect(!HUDRendering.standard.opaqueBackground)
    }

    @Test func rippleAndBreathingDefaultOnAndReduceMotionTurnsThemOff() {
        #expect(HUDRendering.standard.rippleSetting && HUDRendering.standard.breathingSetting)
        #expect(HUDRendering.standard.showsRipple && HUDRendering.standard.breathes)
        let reduced = HUDRendering(accessibility: HUDAccessibility(reduceMotion: true))
        #expect(!reduced.showsRipple && !reduced.breathes)
    }

    @Test func hcTokensUnderIncreaseContrast() {
        let hc = HUDAccessibility(increaseContrast: true)
        for dark in [false, true] {
            let q = HUDHex.palette(dark: dark)
            #expect(hex(HUDColor.line(hc), dark: dark) == q.hcLine)
            #expect(hex(HUDColor.line(.standard), dark: dark) == q.lineStrong)
            #expect(hex(HUDColor.secondaryText(hc), dark: dark) == q.hcTextSecondary)
        }
        #expect(HUDMetrics.focusRing(hc) == 3 && HUDMetrics.focusRing(.standard) == 2)
    }

    @MainActor @Test func environmentFollowsFlagsAndIgnoresRetiredKeys() {
        // Retired keys left in an old settings file must not affect rendering.
        let file = makeTempDirectory().appendingPathComponent("settings.json")
        try? #"{"appearance.ripple": false, "appearance.breathing": false, "appearance.style": "system"}"#
            .write(to: file, atomically: true, encoding: .utf8)
        let settings = SettingsStore(fileURL: file)
        var flags = HUDAccessibility.standard
        let env = HUDEnvironment(settings: settings, readFlags: { flags }, observeSystem: false)
        var seen: [HUDRendering] = []
        let token = env.observe { seen.append($0) }
        #expect(env.rendering.showsRipple && env.rendering.breathes)
        flags.reduceMotion = true
        env.refresh()
        #expect(env.accessibility.reduceMotion)
        #expect(!env.rendering.showsRipple && !env.rendering.breathes)
        env.refresh()   // unchanged: no notification
        #expect(seen.count == 1)
        flags.reduceMotion = false
        env.refresh()
        #expect(env.rendering.rippleSetting && env.rendering.breathingSetting)
        #expect(env.rendering.showsRipple && env.rendering.breathes)
        _ = token
    }
}

@Suite struct HUDFormatTests {
    let thin = HUDFormat.thinSpace

    @Test func valueAndUnitWithThinSpace() {
        #expect(HUDFormat.value(41.23, unit: .celsius, fractionDigits: 1) == "41.2\(thin)°C")
        #expect(HUDFormat.value(12.4, unit: .watts, fractionDigits: 1) == "12.4\(thin)W")
        #expect(HUDFormat.value(42, unit: .percent) == "42\(thin)%")
        #expect(HUDFormat.value(7, unit: .count) == "7")
    }

    @Test func siPrefixesKeepFourDigitsAtMost() {
        #expect(HUDFormat.value(842_000, unit: .bytesPerSecond) == "842\(thin)kB/s")
        #expect(HUDFormat.value(1_210_000_000, unit: .bytes) == "1.21\(thin)GB")
        #expect(HUDFormat.value(12_340_000, unit: .bytes) == "12.3\(thin)MB")
        #expect(HUDFormat.value(999_960, unit: .bytes) == "1.00\(thin)MB")
        #expect(HUDFormat.value(512, unit: .bytes) == "512\(thin)B")
        #expect(HUDFormat.value(3_228_000_000, unit: .hertz) == "3.23\(thin)GHz")
    }

    @Test func signedQuantities() {
        #expect(HUDFormat.value(-8.3, unit: .watts, fractionDigits: 1, signed: true) == "-8.3\(thin)W")
        #expect(HUDFormat.value(21.6, unit: .watts, fractionDigits: 1, signed: true) == "+21.6\(thin)W")
        #expect(HUDFormat.value(0, unit: .watts, fractionDigits: 1, signed: true) == "0.0\(thin)W")
        #expect(HUDFormat.value(-0.01, unit: .watts, fractionDigits: 1) == "0.0\(thin)W")
    }

    @Test func paddingToAFixedWidth() {
        let s = HUDFormat.value(5, unit: .percent, width: 3)
        #expect(s == "\(HUDFormat.figureSpace)\(HUDFormat.figureSpace)5\(thin)%")
    }

    @Test func nonFiniteAndReadings() {
        #expect(HUDFormat.value(.nan, unit: .watts) == "--\(thin)W")
        let d = FakeSensorHub.descriptor("cpu.load.perCore", unit: .percent)
        #expect(HUDFormat.reading(.vector([10, 20]), descriptor: d) == "15.0\(thin)%")
        #expect(HUDFormat.reading(.flag(true), descriptor: d) == "ON")
        #expect(HUDFormat.reading(.text("AC"), descriptor: d) == "AC")
    }

    @Test func durations() {
        #expect(HUDFormat.duration(3 * 3600 + 12 * 60) == "3:12")
        #expect(HUDFormat.duration(65) == "1:05")
        #expect(HUDFormat.duration(-1) == "--:--")
    }
}

@Suite struct ScreenGeometryTests {
    /// SENSORS.md section 2: the target Mac's built-in display.
    @Test func notchOfTheTargetMac() {
        let info = ScreenGeometry.notch(frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
                                        leftArea: CGRect(x: 0, y: 924, width: 646, height: 32),
                                        rightArea: CGRect(x: 825, y: 924, width: 645, height: 32))
        #expect(info?.rect == CGRect(x: 646, y: 924, width: 179, height: 32))
        #expect(info?.menuBarHeight == 32)
    }

    @Test func screenLocalAreasAreOffset() {
        let info = ScreenGeometry.notch(frame: CGRect(x: 1920, y: 0, width: 1470, height: 956), safeAreaTop: 32,
                                        leftArea: CGRect(x: 0, y: 924, width: 646, height: 32),
                                        rightArea: CGRect(x: 825, y: 924, width: 645, height: 32))
        #expect(info?.rect == CGRect(x: 2566, y: 924, width: 179, height: 32))
    }

    @Test func noNotch() {
        #expect(ScreenGeometry.notch(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), safeAreaTop: 0,
                                     leftArea: nil, rightArea: nil) == nil)
    }
}
