import Foundation
import QalmCore

/// Trackpad device list and dimensions from MultitouchSupport (class X). Read once: the device is
/// never started and no contact-frame callback is registered here (that is the force path's job).
final class TrackpadInfoProbe: SensorProbe, @unchecked Sendable {
    static let id = "trackpad.multitouch"
    static let isUndocumented = true
    static let usesPrivateFramework = true
    static let title = "Trackpad hardware (MultitouchSupport)"
    static let metricIDs: [MetricID] = ["trackpad.info"]

    // Verified by disassembly on macOS 26.5.2: IsBuiltIn/SupportsForce (device) -> bool;
    // GetFamilyID (device, int32 *) -> status; GetSensorSurfaceDimensions (device, int32 *, int32 *)
    // -> status, in 1/100 mm.
    typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    typealias DeviceBool = @convention(c) (UnsafeMutableRawPointer) -> Bool
    typealias DeviceInt = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>) -> Int32
    typealias DeviceDims = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32

    /// One multitouch device as MultitouchSupport describes it.
    struct Device: Equatable, Sendable {
        var builtIn: Bool
        /// Surface in 1/100 mm, as the framework reports it.
        var widthHundredthsMM: Int32
        var heightHundredthsMM: Int32
        var supportsForce: Bool?
        var family: Int32?
    }

    /// "Built-in · 121.9 × 74.1 mm · Force Touch · family 110"; devices joined with "; ".
    static func infoText(_ devices: [Device]) -> String? {
        guard !devices.isEmpty else { return nil }
        let ordered = devices.filter(\.builtIn) + devices.filter { !$0.builtIn }
        return ordered.map { d in
            var parts = [d.builtIn ? "Built-in" : "External"]
            if d.widthHundredthsMM > 0, d.heightHundredthsMM > 0 {
                parts.append(String(format: "%.1f × %.1f mm", Double(d.widthHundredthsMM) / 100, Double(d.heightHundredthsMM) / 100))
            }
            if let force = d.supportsForce { parts.append(force ? "Force Touch" : "no Force Touch") }
            if let family = d.family { parts.append("family \(family)") }
            return parts.joined(separator: " · ")
        }.joined(separator: "; ")
    }

    private var cached: String??

    private func read() -> String? {
        if let cached { return cached }
        let mt = PrivateSymbol.multitouchSupport
        guard let createList = PrivateSymbol.load(framework: mt, symbol: "MTDeviceCreateList", as: CreateList.self),
              let isBuiltIn = PrivateSymbol.load(framework: mt, symbol: "MTDeviceIsBuiltIn", as: DeviceBool.self),
              let dims = PrivateSymbol.load(framework: mt, symbol: "MTDeviceGetSensorSurfaceDimensions", as: DeviceDims.self)
        else {
            cached = .some(nil)
            return nil
        }
        let supportsForce = PrivateSymbol.load(framework: mt, symbol: "MTDeviceSupportsForce", as: DeviceBool.self)
        let familyID = PrivateSymbol.load(framework: mt, symbol: "MTDeviceGetFamilyID", as: DeviceInt.self)
        let list = (createList()?.takeRetainedValue() as? [AnyObject]) ?? []
        let devices = list.map { object -> Device in
            let device = Unmanaged.passUnretained(object).toOpaque()
            var w: Int32 = 0, h: Int32 = 0
            if dims(device, &w, &h) != 0 { w = 0; h = 0 }
            var family: Int32 = 0
            let familyOK = familyID.map { $0(device, &family) == 0 } ?? false
            return Device(builtIn: isBuiltIn(device), widthHundredthsMM: w, heightHundredthsMM: h,
                          supportsForce: supportsForce.map { $0(device) }, family: familyOK ? family : nil)
        }
        let text = Self.infoText(devices)
        cached = .some(text)
        return text
    }

    func discover() -> [MetricDescriptor] {
        guard read() != nil else { return [] }
        return [.leaf("trackpad.info", "Trackpad", short: "TPAD", unit: .none,
                      source: .privateFramework("MultitouchSupport.MTDeviceCreateList"), maxDemand: .event,
                      note: "Multitouch devices: built-in or not, sensor surface, Force Touch support, family ID")]
    }

    func sample() -> [MetricReading] {
        guard let text = read() else { return [] }
        return [.text("trackpad.info", text)]
    }
}
