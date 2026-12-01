import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// Pure conversions of the Display group, with values recorded on the target Mac (Mac16,12,
/// macOS 26.5.2): framebuffer registry integers, the Night Shift status buffer, screen geometry.
struct DisplayFormatTests {
    // MARK: 16.16 fixed point (IOMobileFramebufferShim)

    @Test func fixedPointConversion() {
        // IOMFBBrightnessLevel = 11806978 when SENSORS.md read 180.2 nits.
        #expect(abs(DisplayFormat.fixed1616(11_806_978) - 180.16) < 0.01)
        // BLNitsCap 27525384, RTPLCBLNitsCap 34406728, IOMFBIndicatorNitsCap 34385756, Brightness_Scale 69436.
        #expect(abs(DisplayFormat.fixed1616(27_525_384) - 420.0) < 0.01)
        #expect(abs(DisplayFormat.fixed1616(34_406_728) - 525.0) < 0.01)
        #expect(abs(DisplayFormat.fixed1616(34_385_756) - 524.68) < 0.01)
        #expect(abs(DisplayFormat.fixed1616(69_436) - 1.0595) < 0.001)
        #expect(DisplayFormat.fixed1616(65_536) == 1)
        #expect(DisplayFormat.fixed1616(0) == 0)
    }

    // MARK: Slider → nits fallback

    @Test func sliderToNitsFallback() {
        // The one checked point: slider 0.6258 predicts ~178.5 nits against 180.2 read (SENSORS.md rounds the slider).
        #expect(abs(DisplayFormat.estimatedNits(slider: 0.6258) - 178.5) < 0.5)
        #expect(DisplayFormat.estimatedNits(slider: 0) == 0)
        #expect(DisplayFormat.estimatedNits(slider: 1) == 500)
        // Out-of-range sliders are clamped, never extrapolated.
        #expect(DisplayFormat.estimatedNits(slider: 1.4) == 500)
        #expect(DisplayFormat.estimatedNits(slider: -0.2) == 0)
        // Monotonic.
        #expect(DisplayFormat.estimatedNits(slider: 0.4) < DisplayFormat.estimatedNits(slider: 0.5))
    }

    // MARK: Night Shift status buffer

    /// The 64-byte buffer as `-getBlueLightStatus:` filled it on this Mac: active 1, enabled 0,
    /// sunSchedulePermitted 0, mode 0, schedule 22:00 → 07:00, disableFlags 0, available 1.
    static func statusBuffer(enabled: UInt8) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 64)
        b[0] = 1
        b[1] = enabled
        func put(_ value: Int32, at offset: Int) {
            withUnsafeBytes(of: value.littleEndian) { for (i, byte) in $0.enumerated() { b[offset + i] = byte } }
        }
        put(0, at: 4)
        put(22, at: 8); put(0, at: 12); put(7, at: 16); put(0, at: 20)
        b[32] = 1
        return b
    }

    @Test func nightShiftStatusParsing() {
        #expect(DisplayFormat.nightShiftEnabled(status: Self.statusBuffer(enabled: 0)) == false)
        #expect(DisplayFormat.nightShiftEnabled(status: Self.statusBuffer(enabled: 1)) == true)
        // The unexplained `active` byte (offset 0) is ignored.
        var activeOnly = [UInt8](repeating: 0, count: 64)
        activeOnly[0] = 1
        #expect(DisplayFormat.nightShiftEnabled(status: activeOnly) == false)
        #expect(DisplayFormat.nightShiftEnabled(status: [1]) == nil)
        #expect(DisplayFormat.nightShiftEnabled(status: []) == nil)
    }

    // MARK: PPI and sizes

    @Test func ppiFromNativePixelsAndPhysicalSize() throws {
        // 2560 × 1664 panel, CGDisplayScreenSize 290.568 × 188.968 mm: Apple quotes 224 ppi.
        let ppi = try #require(DisplayFormat.ppi(nativePixels: CGSize(width: 2560, height: 1664),
                                                 physicalMM: CGSize(width: 290.568, height: 188.968)))
        #expect(abs(ppi - 223.8) < 0.2)
        #expect(ppi.rounded() == 224)
        // A 27" 4K display: 3840 × 2160 on 596.7 × 335.7 mm ≈ 163 ppi.
        let external = try #require(DisplayFormat.ppi(nativePixels: CGSize(width: 3840, height: 2160),
                                                      physicalMM: CGSize(width: 596.7, height: 335.7)))
        #expect(external.rounded() == 163)
        #expect(DisplayFormat.ppi(nativePixels: CGSize(width: 2560, height: 1664), physicalMM: .zero) == nil)
        #expect(DisplayFormat.ppi(nativePixels: .zero, physicalMM: CGSize(width: 290, height: 189)) == nil)
    }

    @Test func sizeAndResolutionText() {
        #expect(DisplayFormat.physicalSizeText(CGSize(width: 290.568, height: 188.968)) == "290.6 × 189.0 mm (13.6″)")
        #expect(DisplayFormat.resolutionText(points: CGSize(width: 1470, height: 956), pixels: CGSize(width: 2940, height: 1912),
                                             native: CGSize(width: 2560, height: 1664))
            == "1470 × 956 pt · 2940 × 1912 px (panel 2560 × 1664)")
        #expect(DisplayFormat.resolutionText(points: CGSize(width: 2560, height: 1664), pixels: CGSize(width: 2560, height: 1664),
                                             native: CGSize(width: 2560, height: 1664))
            == "2560 × 1664 pt · 2560 × 1664 px")
        #expect(DisplayFormat.vendorModelText(vendor: 1552, model: 41059) == "vendor 0x0610 Apple · model 41059")
        #expect(DisplayFormat.vendorModelText(vendor: 0x10AC, model: 16_620) == "vendor 0x10AC · model 16620")
    }

    // MARK: Panel identity

    @Test func panelIDKeepsManufacturerIDsOnly() throws {
        let attributes: [String: Any] = [
            "ProductAttributes": ["ManufacturerID": "00-10-fa", "ProductID": NSNumber(value: 62_900_604_580_929),
                                  "LegacyManufacturerID": NSNumber(value: 1552)],
            "TiledDisplayInfo": [String: Any](),
        ]
        let text = try #require(DisplayFormat.panelIDText(attributes))
        #expect(text == "manufacturer 00-10-fa · legacy ID 1552 (0x0610)")
        #expect(!text.contains("62900604580929"))
        #expect(DisplayFormat.panelIDText([:]) == nil)
        #expect(DisplayFormat.panelIDText(["ProductAttributes": [String: Any]()]) == nil)
    }

    // MARK: Notch

    @Test func notchText() throws {
        // NSScreen on this Mac: frame 1470 × 956, safe-area top 32, aux areas as recorded in SENSORS.md.
        let notch = try #require(ScreenGeometry.notch(frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
                                                      leftArea: CGRect(x: 0, y: 924, width: 646, height: 32),
                                                      rightArea: CGRect(x: 825, y: 924, width: 645, height: 32)))
        // Menu bar height = frame.maxY (956) − visibleFrame.maxY (923).
        #expect(DisplayFormat.notchText(notch, menuBarHeight: 33) == "179 × 32 pt at x 646, y 924 · menu bar 33 pt")
    }

    // MARK: Modes and external displays

    static func mode(_ w: CGFloat, _ h: CGFloat, scale: CGFloat = 1, hz: Double = 60) -> DisplayFormat.DisplayMode {
        DisplayFormat.DisplayMode(points: CGSize(width: w, height: h), pixels: CGSize(width: w * scale, height: h * scale), refresh: hz)
    }

    @Test func modesText() {
        let modes = [Self.mode(1280, 832, scale: 2), Self.mode(1470, 956, scale: 2), Self.mode(1470, 956, scale: 2),
                     Self.mode(2560, 1664), Self.mode(1920, 1080, hz: 59.94)]
        #expect(DisplayFormat.modesText(modes, current: Self.mode(1470, 956, scale: 2))
            == "4 modes: 1280×832@2x, 1470×956@2x*, 2560×1664, 1920×1080 59.94 Hz")
        #expect(DisplayFormat.modesText([], current: nil) == "0 modes: ")
    }

    @Test func externalListText() {
        #expect(DisplayFormat.externalListText([]) == "None connected")
        let dell = DisplayFormat.ExternalDisplay(name: "DELL U2720Q", mode: Self.mode(1920, 1080, scale: 2))
        #expect(DisplayFormat.externalListText([dell]) == "1 · DELL U2720Q 3840 × 2160 (looks like 1920 × 1080) @ 60 Hz")
        let tv = DisplayFormat.ExternalDisplay(name: "LG TV", mode: Self.mode(1920, 1080, hz: 59.94))
        let unknown = DisplayFormat.ExternalDisplay(name: "Display 0", mode: Self.mode(1024, 768, hz: 0))
        #expect(DisplayFormat.externalListText([dell, tv, unknown])
            == "3 · DELL U2720Q 3840 × 2160 (looks like 1920 × 1080) @ 60 Hz; LG TV 1920 × 1080 @ 59.94 Hz; Display 0 1024 × 768")
    }

    @Test func refreshText() {
        #expect(DisplayFormat.refreshText(60) == "60 Hz")
        #expect(DisplayFormat.refreshText(120) == "120 Hz")
        #expect(DisplayFormat.refreshText(59.94) == "59.94 Hz")
        #expect(DisplayFormat.refreshText(0) == nil)
    }
}
