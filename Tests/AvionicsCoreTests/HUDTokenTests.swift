import Foundation
import SwiftUI
import Testing
@testable import AvionicsCore

@Suite struct HUDContrastTests {
    /// Spec 5.9 item 1: every text token on every surface token is at least 4.5:1.
    @Test func everyTextTokenMeetsAAOnEverySurface() {
        for surface in HUDHex.surfaces {
            for text in HUDHex.texts {
                let ratio = HUDHex.contrast(text.hex, surface.hex)
                #expect(ratio >= 4.5, "\(text.name) on \(surface.name): \(ratio)")
            }
        }
    }

    @Test func publishedRatiosAgainstPanel() {
        func ratio(_ hex: UInt32) -> Double { (HUDHex.contrast(hex, HUDHex.panel) * 10).rounded() / 10 }
        #expect(ratio(HUDHex.textPrimary) == 16.8)
        #expect(ratio(HUDHex.textSecondary) == 8.6)
        #expect(ratio(HUDHex.textTertiary) == 5.3)
        #expect(HUDHex.contrast(0xFFFFFF, 0x000000) > 20.9)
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

    /// Spec 5.9 item 3: with Reduce Motion no view runs a spring.
    @Test func reduceMotionTurnsEverythingIntoFade() {
        for kind in HUDMotion.Kind.allCases {
            #expect(HUDMotion.resolved(kind, for: reduced) == HUDMotion.fade)
        }
        #expect(HUDMotion.bootDelay(row: 5, for: reduced) == 0)
        #expect(!HUDMotion.allowsDecorativeMotion(reduced))
        #expect(HUDMotion.pulseCount(for: reduced) == 0)
    }

    @Test func standardMotion() {
        #expect(HUDMotion.resolved(.snap, for: .standard) == HUDMotion.snap)
        #expect(HUDMotion.resolved(.island, for: .standard) == HUDMotion.island)
        #expect(HUDMotion.resolved(.sweep, for: .standard) == HUDMotion.sweep)
        #expect(HUDMotion.bootDelay(row: 0, for: .standard) == 0)
        #expect(abs(HUDMotion.bootDelay(row: 3, for: .standard) - 0.06) < 1e-9)
        #expect(HUDMotion.bootDelay(row: 50, for: .standard) == HUDMotion.bootStaggerCap)
        #expect(HUDMotion.pulseCount(for: .standard) == 2)
    }
}

@Suite struct HUDRenderingTests {
    @Test func increaseContrastRemovesGlowGridAndScanlines() {
        let r = HUDRendering(accessibility: HUDAccessibility(increaseContrast: true))
        #expect(!r.showsGlow && !r.showsGrid && !r.showsScanlines && r.opaqueBackground)
    }

    @Test func reduceTransparencyRemovesScanlinesOnly() {
        let r = HUDRendering(accessibility: HUDAccessibility(reduceTransparency: true))
        #expect(r.showsGlow && r.showsGrid && !r.showsScanlines && r.opaqueBackground)
    }

    @Test func settingsSwitchLayersOff() {
        let r = HUDRendering(glowSetting: false, gridSetting: false, scanlinesSetting: false)
        #expect(!r.showsGlow && !r.showsGrid && !r.showsScanlines && !r.opaqueBackground)
        #expect(HUDRendering.standard.showsGlow)
    }

    @Test func hcTokensUnderIncreaseContrast() {
        let hc = HUDAccessibility(increaseContrast: true)
        #expect(HUDColor.line(hc) == HUDColor.hcLine)
        #expect(HUDColor.line(.standard) == HUDColor.lineStrong)
        #expect(HUDColor.secondaryText(hc) == HUDColor.hcTextSecondary)
    }

    @MainActor @Test func environmentFollowsFlagsAndSettings() {
        let settings = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
        var flags = HUDAccessibility.standard
        let env = HUDEnvironment(settings: settings, readFlags: { flags }, observeSystem: false)
        var seen: [HUDRendering] = []
        let token = env.observe { seen.append($0) }
        #expect(env.style == .hud)
        flags.reduceMotion = true
        env.refresh()
        #expect(env.accessibility.reduceMotion)
        settings.set(.appearanceGlow, false)
        #expect(!env.rendering.showsGlow)
        env.refresh()   // unchanged: no notification
        #expect(seen.count == 2)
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
