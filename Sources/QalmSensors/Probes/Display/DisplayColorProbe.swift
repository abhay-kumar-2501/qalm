import Foundation
import QalmCore

/// True Tone and Night Shift from CoreBrightness (class X): `CBTrueToneClient` and
/// `CBBlueLightClient`, looked up at runtime and called through `method(for:)`. Getters only.
final class DisplayColorProbe: SensorProbe, @unchecked Sendable {
    static let id = "display.corebrightness"
    static let isUndocumented = true
    static let usesPrivateFramework = true
    static let title = "True Tone and Night Shift (CoreBrightness)"
    static let metricIDs: [MetricID] = ["display.trueTone", "display.nightShift", "display.nightShiftStrength"]

    // Type encodings verified on macOS 26.5.2: -supported/-available/-enabled "B16@0:8";
    // -getBlueLightStatus: "B24@0:8^{?=BBBi{?={?=ii}{?=ii}}QB}16"; -getStrength: "B24@0:8^f16".
    typealias BoolGetter = @convention(c) (NSObject, Selector) -> Bool
    typealias PointerGetter = @convention(c) (NSObject, Selector, UnsafeMutableRawPointer) -> Bool

    private var trueTone: NSObject?
    private var blueLight: NSObject?
    private var loaded = false

    private func load() {
        guard !loaded else { return }
        loaded = true
        let cb = PrivateSymbol.coreBrightness
        trueTone = PrivateSymbol.objcClass(framework: cb, name: "CBTrueToneClient")?.init()
        blueLight = PrivateSymbol.objcClass(framework: cb, name: "CBBlueLightClient")?.init()
    }

    private func bool(_ object: NSObject?, _ selector: String) -> Bool? {
        guard let object, let (fn, sel) = ObjC.method(object, selector, as: BoolGetter.self) else { return nil }
        return fn(object, sel)
    }

    private func trueToneEnabled() -> Bool? {
        // Shown only where the panel supports it and it is available now.
        guard bool(trueTone, "supported") == true, bool(trueTone, "available") == true else { return nil }
        return bool(trueTone, "enabled")
    }

    private func nightShiftStatus() -> [UInt8]? {
        guard let blueLight, let (fn, sel) = ObjC.method(blueLight, "getBlueLightStatus:", as: PointerGetter.self) else { return nil }
        // The struct is 40 bytes; over-allocate and zero (SENSORS.md).
        var buffer = [UInt8](repeating: 0, count: 64)
        let ok = buffer.withUnsafeMutableBytes { fn(blueLight, sel, $0.baseAddress!) }
        return ok ? buffer : nil
    }

    private func nightShiftStrength() -> Double? {
        guard let blueLight, let (fn, sel) = ObjC.method(blueLight, "getStrength:", as: PointerGetter.self) else { return nil }
        var buffer = [Float](repeating: -1, count: 4)
        let ok = buffer.withUnsafeMutableBytes { fn(blueLight, sel, $0.baseAddress!) }
        let value = Double(buffer[0])
        return ok && (0...1).contains(value) ? value * 100 : nil
    }

    func discover() -> [MetricDescriptor] {
        load()
        var out: [MetricDescriptor] = []
        if trueToneEnabled() != nil {
            out.append(.leaf("display.trueTone", "True Tone", short: "TT", unit: .none,
                             source: .privateFramework("CoreBrightness.CBTrueToneClient -enabled"), maxDemand: .slow))
        }
        if let status = nightShiftStatus(), DisplayFormat.nightShiftEnabled(status: status) != nil {
            out.append(.leaf("display.nightShift", "Night Shift", short: "NS", unit: .none,
                             source: .privateFramework("CoreBrightness.CBBlueLightClient -getBlueLightStatus:"),
                             maxDemand: .slow, note: "On now; read from a reverse-engineered status struct"))
        }
        if nightShiftStrength() != nil {
            out.append(.leaf("display.nightShiftStrength", "Night Shift warmth", short: "WARM", unit: .percent,
                             source: .privateFramework("CoreBrightness.CBBlueLightClient -getStrength:"),
                             maxDemand: .slow, range: 0...100, digits: 0,
                             note: "Warmth setting, applied while Night Shift is on"))
        }
        return out
    }

    func sample() -> [MetricReading] {
        load()
        let now = Date()
        var out: [MetricReading] = []
        if let on = trueToneEnabled() { out.append(.flag("display.trueTone", on, at: now)) }
        if let status = nightShiftStatus(), let on = DisplayFormat.nightShiftEnabled(status: status) {
            out.append(.flag("display.nightShift", on, at: now))
        }
        if let strength = nightShiftStrength() { out.append(.number("display.nightShiftStrength", strength, at: now)) }
        return out
    }
}
