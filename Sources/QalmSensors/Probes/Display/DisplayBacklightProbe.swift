import CoreGraphics
import Foundation
import IOKit
import QalmCore

/// Built-in backlight: slider position, auto-brightness and can-change from DisplayServices
/// (class X), plus the commanded luminance and its cap from the panel framebuffer's IORegistry
/// entry (undocumented keys). One probe because the nits fallback needs the slider.
/// Read-only: no DisplayServices setter is ever looked up.
final class DisplayBacklightProbe: SensorProbe, @unchecked Sendable {
    static let id = "display.backlight"
    static let isUndocumented = true
    static let usesPrivateFramework = true
    static let title = "Display brightness and luminance (DisplayServices, framebuffer)"
    static let metricIDs: [MetricID] = [
        "display.nits", "display.nitsCap", "display.brightness", "display.autoBrightness", "display.canChangeBrightness",
    ]

    // Signatures verified on macOS 26.5.2 by disassembly. AmbientLightCompensationEnabled is
    // (display, bool *out) -> status, NOT (display) -> Bool as SENSORS.md lists: called with one
    // argument it writes through a garbage pointer and crashes.
    typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias DisplayBool = @convention(c) (CGDirectDisplayID) -> Bool
    typealias BoolOut = @convention(c) (CGDirectDisplayID, UnsafeMutableRawPointer) -> Int32

    private struct Symbols {
        var getBrightness: GetBrightness?
        var canChange: DisplayBool?
        var hasAuto: DisplayBool?
        var autoEnabled: BoolOut?
    }

    private var symbols: Symbols?
    private var framebuffer: io_service_t = 0

    deinit {
        if framebuffer != 0 { IOObjectRelease(framebuffer) }
    }

    private func loadSymbols() -> Symbols {
        if let symbols { return symbols }
        let ds = PrivateSymbol.displayServices
        let s = Symbols(
            getBrightness: PrivateSymbol.load(framework: ds, symbol: "DisplayServicesGetBrightness", as: GetBrightness.self),
            canChange: PrivateSymbol.load(framework: ds, symbol: "DisplayServicesCanChangeBrightness", as: DisplayBool.self),
            hasAuto: PrivateSymbol.load(framework: ds, symbol: "DisplayServicesHasAmbientLightCompensation", as: DisplayBool.self),
            autoEnabled: PrivateSymbol.load(framework: ds, symbol: "DisplayServicesAmbientLightCompensationEnabled", as: BoolOut.self))
        symbols = s
        return s
    }

    private func panelEntry() -> io_service_t {
        if framebuffer == 0 { framebuffer = PanelFramebuffer.entry() }
        return framebuffer
    }

    private func fixed(_ key: String) -> Double? {
        var value = IORegistry.number(panelEntry(), key)
        if value == nil, framebuffer != 0 {
            // The entry may have been replaced (display reconfiguration): look it up once more.
            IOObjectRelease(framebuffer)
            framebuffer = 0
            value = IORegistry.number(panelEntry(), key)
        }
        return value.map(DisplayFormat.fixed1616)
    }

    private func slider(_ s: Symbols, _ display: CGDirectDisplayID) -> Double? {
        guard let get = s.getBrightness else { return nil }
        var value: Float = -1
        guard get(display, &value) == 0, value >= 0, value <= 1 else { return nil }
        return Double(value)
    }

    func discover() -> [MetricDescriptor] {
        guard let display = DisplayList.builtIn() else { return [] }
        let s = loadSymbols()
        let fb = "IORegistry IOMobileFramebufferShim (entry with BLNitsCap)"
        var out: [MetricDescriptor] = []
        if fixed("IOMFBBrightnessLevel") != nil {
            out.append(.leaf("display.nits", "Display luminance", short: "NITS", unit: .nits,
                             source: .undocumentedKey("\(fb).IOMFBBrightnessLevel ÷ 65536"), maxDemand: .live,
                             range: 0...600, digits: 0, history: true,
                             note: "Luminance the display controller commands now, from Apple's factory calibration; not a meter reading"))
        } else if slider(s, display) != nil {
            out.append(.leaf("display.nits", "Display luminance", short: "NITS", unit: .nits,
                             source: .derived("500 × display.brightness^2.2"), maxDemand: .live,
                             range: 0...600, digits: 0, history: true,
                             note: "estimated; checked at one brightness only"))
        }
        if fixed("BLNitsCap") != nil {
            out.append(.leaf("display.nitsCap", "Luminance cap", short: "CAP", unit: .nits,
                             source: .undocumentedKey("\(fb).BLNitsCap ÷ 65536"), maxDemand: .slow, digits: 0,
                             note: "current cap (meaning inferred)"))
        }
        if slider(s, display) != nil {
            out.append(.leaf("display.brightness", "Brightness", short: "BRT", unit: .percent,
                             source: .privateFramework("DisplayServices.DisplayServicesGetBrightness"), maxDemand: .live,
                             range: 0...100, digits: 0, history: true,
                             note: "Brightness slider position"))
        }
        if let has = s.hasAuto, s.autoEnabled != nil, has(display) {
            out.append(.leaf("display.autoBrightness", "Auto-brightness", short: "AUTO", unit: .none,
                             source: .privateFramework("DisplayServices.DisplayServicesAmbientLightCompensationEnabled"),
                             maxDemand: .slow))
        }
        if s.canChange != nil {
            out.append(.leaf("display.canChangeBrightness", "Brightness adjustable", short: "ADJ", unit: .none,
                             source: .privateFramework("DisplayServices.DisplayServicesCanChangeBrightness"),
                             maxDemand: .event))
        }
        return out
    }

    func sample() -> [MetricReading] {
        guard let display = DisplayList.builtIn() else { return [] }
        let s = loadSymbols()
        let now = Date()
        var out: [MetricReading] = []
        let level = slider(s, display)
        if let level {
            out.append(.number("display.brightness", level * 100, at: now))
        }
        if let nits = fixed("IOMFBBrightnessLevel") {
            out.append(.number("display.nits", nits, at: now))
        } else if let level {
            out.append(.number("display.nits", DisplayFormat.estimatedNits(slider: level), quality: .estimated, at: now))
        }
        if let cap = fixed("BLNitsCap") {
            out.append(.number("display.nitsCap", cap, at: now))
        }
        if let has = s.hasAuto, let enabled = s.autoEnabled, has(display) {
            // Over-allocated, zeroed out-buffer for the C bool.
            var buffer = [UInt8](repeating: 0, count: 8)
            let status = buffer.withUnsafeMutableBytes { enabled(display, $0.baseAddress!) }
            if status == 0 { out.append(.flag("display.autoBrightness", buffer[0] != 0, at: now)) }
        }
        if let canChange = s.canChange {
            out.append(.flag("display.canChangeBrightness", canChange(display), at: now))
        }
        return out
    }
}
