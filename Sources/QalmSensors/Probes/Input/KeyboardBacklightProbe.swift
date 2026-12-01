import Foundation
import QalmCore

/// Built-in keyboard backlight level and auto-adjust from CoreBrightness `KeyboardBrightnessClient`
/// (class X). Getters only. The `kbd-backlight` registry node has no level property (SENSORS.md).
final class KeyboardBacklightProbe: SensorProbe, @unchecked Sendable {
    static let id = "keyboard.backlight"
    static let isUndocumented = true
    static let usesPrivateFramework = true
    static let title = "Keyboard backlight (CoreBrightness)"
    static let metricIDs: [MetricID] = ["keyboard.backlight", "keyboard.backlightAuto"]

    // Type encodings verified on macOS 26.5.2: -copyKeyboardBacklightIDs "@16@0:8" (returns +1);
    // -brightnessForKeyboard: "f24@0:8Q16"; -isAutoBrightnessEnabledForKeyboard: and
    // -isKeyboardBuiltIn: "B24@0:8Q16".
    typealias CopyIDs = @convention(c) (NSObject, Selector) -> Unmanaged<NSArray>?
    typealias LevelForKeyboard = @convention(c) (NSObject, Selector, UInt64) -> Float
    typealias FlagForKeyboard = @convention(c) (NSObject, Selector, UInt64) -> Bool

    private var client: NSObject?
    private var keyboardID: UInt64?
    private var loaded = false

    /// Picks the built-in keyboard's backlight ID (cached: the list is read once).
    static func builtInID(_ ids: [UInt64], isBuiltIn: (UInt64) -> Bool) -> UInt64? {
        ids.first(where: isBuiltIn)
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let cls = PrivateSymbol.objcClass(framework: PrivateSymbol.coreBrightness, name: "KeyboardBrightnessClient") else { return }
        let c = cls.init()
        client = c
        guard let (copy, copySel) = ObjC.method(c, "copyKeyboardBacklightIDs", as: CopyIDs.self),
              let (builtIn, builtInSel) = ObjC.method(c, "isKeyboardBuiltIn:", as: FlagForKeyboard.self) else { return }
        let ids = (copy(c, copySel)?.takeRetainedValue() as? [NSNumber] ?? []).map(\.uint64Value)
        keyboardID = Self.builtInID(ids) { builtIn(c, builtInSel, $0) }
    }

    private func level() -> Double? {
        guard let client, let id = keyboardID,
              let (fn, sel) = ObjC.method(client, "brightnessForKeyboard:", as: LevelForKeyboard.self) else { return nil }
        let value = Double(fn(client, sel, id))
        return (0...1).contains(value) ? value * 100 : nil
    }

    private func auto() -> Bool? {
        guard let client, let id = keyboardID,
              let (fn, sel) = ObjC.method(client, "isAutoBrightnessEnabledForKeyboard:", as: FlagForKeyboard.self) else { return nil }
        return fn(client, sel, id)
    }

    func discover() -> [MetricDescriptor] {
        load()
        var out: [MetricDescriptor] = []
        if level() != nil {
            out.append(.leaf("keyboard.backlight", "Keyboard backlight", short: "KBD", unit: .percent,
                             source: .privateFramework("CoreBrightness.KeyboardBrightnessClient -brightnessForKeyboard:"),
                             maxDemand: .live, range: 0...100, digits: 0, history: true))
        }
        if auto() != nil {
            out.append(.leaf("keyboard.backlightAuto", "Keyboard auto-brightness", short: "KAUT", unit: .none,
                             source: .privateFramework("CoreBrightness.KeyboardBrightnessClient -isAutoBrightnessEnabledForKeyboard:"),
                             maxDemand: .live))
        }
        return out
    }

    func sample() -> [MetricReading] {
        load()
        let now = Date()
        var out: [MetricReading] = []
        if let level = level() { out.append(.number("keyboard.backlight", level, at: now)) }
        if let auto = auto() { out.append(.flag("keyboard.backlightAuto", auto, at: now)) }
        return out
    }
}
