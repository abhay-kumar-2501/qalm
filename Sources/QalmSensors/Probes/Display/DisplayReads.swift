import AppKit
import CoreGraphics
import Foundation
import IOKit
import QalmCore

/// Runs AppKit reads (NSScreen) on the main thread. Probes run on the hub's serial queue, but in
/// unit tests the hub may run inline on the main thread, where a `sync` hop would deadlock.
enum DisplayMainThread {
    static func run<T: Sendable>(_ body: @MainActor () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(body) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
    }
}

/// CoreGraphics display list reads (thread-safe, public).
enum DisplayList {
    /// Active (drawable) displays, built-in first.
    static func active() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count))).sorted { CGDisplayIsBuiltin($0) != 0 && CGDisplayIsBuiltin($1) == 0 }
    }

    /// The built-in panel while it is active, nil when the lid is closed or there is none.
    static func builtIn() -> CGDirectDisplayID? {
        active().first { CGDisplayIsBuiltin($0) != 0 }
    }

    /// The display the single-display leaves describe: the built-in panel, else the main display.
    static func primary() -> CGDirectDisplayID? {
        builtIn() ?? (active().isEmpty ? nil : CGMainDisplayID())
    }
}

/// The built-in panel's `IOMobileFramebufferShim` entry: the one that carries `BLNitsCap`
/// (SENSORS.md section 1). Matched by property, never by class name alone.
enum PanelFramebuffer {
    static func entry() -> io_service_t {
        IOServiceGetMatchingService(kIOMainPortDefault, ["IOPropertyExistsMatch": "BLNitsCap"] as CFDictionary)
    }
}

/// Pure conversions and formatting for the Display group, unit-tested with fixtures.
enum DisplayFormat {
    /// IOMobileFramebuffer values are 16.16 fixed point.
    static func fixed1616(_ raw: Double) -> Double { raw / 65536 }

    /// Fallback when `IOMFBBrightnessLevel` is missing: a gamma-2.2 mapping of the slider onto a
    /// 500-nit panel. Checked at one brightness only (SENSORS.md), so always published as estimated.
    static func estimatedNits(slider: Double) -> Double {
        500 * pow(min(max(slider, 0), 1), 2.2)
    }

    /// Night Shift "on now" from the `CBBlueLightClient -getBlueLightStatus:` buffer. Layout
    /// (type encoding `{BBB i {{ii}{ii}} Q B}`): active 0, enabled 1, sunSchedulePermitted 2,
    /// mode 4, schedule 8..<24, disableFlags 24, available 32. Only `enabled` is trusted.
    static func nightShiftEnabled(status: [UInt8]) -> Bool? {
        guard status.count >= 2 else { return nil }
        return status[1] != 0
    }

    /// Pixels per inch from the native pixel size and the physical size (diagonal over diagonal,
    /// so non-square aspect ratios agree with the per-axis figure for square pixels).
    static func ppi(nativePixels: CGSize, physicalMM: CGSize) -> Double? {
        guard nativePixels.width > 0, nativePixels.height > 0, physicalMM.width > 0, physicalMM.height > 0 else { return nil }
        let pixelDiagonal = (nativePixels.width * nativePixels.width + nativePixels.height * nativePixels.height).squareRoot()
        let inchDiagonal = (physicalMM.width * physicalMM.width + physicalMM.height * physicalMM.height).squareRoot() / 25.4
        return Double(pixelDiagonal / inchDiagonal)
    }

    static func physicalSizeText(_ mm: CGSize) -> String {
        let inches = (mm.width * mm.width + mm.height * mm.height).squareRoot() / 25.4
        return String(format: "%.1f × %.1f mm (%.1f″)", mm.width, mm.height, inches)
    }

    static func resolutionText(points: CGSize, pixels: CGSize, native: CGSize?) -> String {
        var text = "\(Int(points.width)) × \(Int(points.height)) pt · \(Int(pixels.width)) × \(Int(pixels.height)) px"
        if let native, native != pixels {
            text += " (panel \(Int(native.width)) × \(Int(native.height)))"
        }
        return text
    }

    static func vendorModelText(vendor: UInt32, model: UInt32) -> String {
        let name = vendor == 0x610 ? " Apple" : ""
        return String(format: "vendor 0x%04X%@ · model %u", vendor, name, model)
    }

    /// `DisplayAttributes.ProductAttributes` → manufacturer IDs only (no product or serial numbers).
    static func panelIDText(_ attributes: [String: Any]) -> String? {
        guard let product = attributes["ProductAttributes"] as? [String: Any] else { return nil }
        var parts: [String] = []
        if let maker = product["ManufacturerID"] as? String { parts.append("manufacturer \(maker)") }
        if let legacy = (product["LegacyManufacturerID"] as? NSNumber)?.intValue {
            parts.append(String(format: "legacy ID %d (0x%04X)", legacy, legacy))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func notchText(_ notch: NotchInfo, menuBarHeight: CGFloat) -> String {
        let r = notch.rect
        return "\(Int(r.width)) × \(Int(r.height)) pt at x \(Int(r.minX)), y \(Int(r.minY)) · menu bar \(Int(menuBarHeight)) pt"
    }

    struct DisplayMode: Equatable, Sendable {
        var points: CGSize
        var pixels: CGSize
        var refresh: Double
    }

    /// "60 Hz" or "59.94 Hz"; nil for 0 (unknown).
    static func refreshText(_ hz: Double) -> String? {
        guard hz > 0 else { return nil }
        return hz.rounded() == hz ? "\(Int(hz)) Hz" : String(format: "%.2f Hz", hz)
    }

    /// One mode as "1470×956@2x" (the "looks like" size; `@2x` when the backing store is HiDPI).
    static func modeText(_ m: DisplayMode) -> String {
        let scale = m.points.width > 0 ? m.pixels.width / m.points.width : 1
        let suffix = scale >= 1.5 ? "@\(Int(scale.rounded()))x" : ""
        return "\(Int(m.points.width))×\(Int(m.points.height))\(suffix)"
    }

    /// `display.modes`: the count, then every distinct mode, the current one starred.
    static func modesText(_ modes: [DisplayMode], current: DisplayMode?) -> String {
        var seen = Set<String>()
        var items: [String] = []
        for m in modes {
            var t = modeText(m)
            if let r = refreshText(m.refresh), r != "60 Hz" { t += " \(r)" }
            guard seen.insert(t).inserted else { continue }
            items.append(current == m ? t + "*" : t)
        }
        return "\(items.count) modes: " + items.joined(separator: ", ")
    }

    struct ExternalDisplay: Equatable, Sendable {
        var name: String
        var mode: DisplayMode
    }

    /// `display.external.list`: the count, then per display its name, mode and refresh.
    static func externalListText(_ displays: [ExternalDisplay]) -> String {
        guard !displays.isEmpty else { return "None connected" }
        let items = displays.map { d -> String in
            var t = "\(d.name) \(Int(d.mode.pixels.width)) × \(Int(d.mode.pixels.height))"
            if d.mode.points != d.mode.pixels {
                t += " (looks like \(Int(d.mode.points.width)) × \(Int(d.mode.points.height)))"
            }
            if let r = refreshText(d.mode.refresh) { t += " @ \(r)" }
            return t
        }
        return "\(displays.count) · " + items.joined(separator: "; ")
    }
}
