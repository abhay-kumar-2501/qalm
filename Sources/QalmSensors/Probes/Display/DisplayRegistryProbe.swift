import Foundation
import IOKit
import QalmCore

/// Ambient light and panel identity from undocumented IORegistry keys (class U).
/// The light sensor is matched by its `CurrentLux` property, never by its SoC-specific class name
/// (`AppleSPUVD6286` on the M4). Panel identity is the manufacturer IDs only: no product number,
/// no serial.
final class DisplayRegistryProbe: SensorProbe, @unchecked Sendable {
    static let id = "display.registry"
    static let isUndocumented = true
    static let title = "Ambient light and panel identity (IORegistry)"
    static let metricIDs: [MetricID] = ["display.ambientLux", "display.panelID"]

    private var lightSensor: io_service_t = 0
    private var panelID: String?
    private var panelIDRead = false

    deinit {
        if lightSensor != 0 { IOObjectRelease(lightSensor) }
    }

    private func lux() -> Double? {
        if lightSensor == 0 {
            lightSensor = IOServiceGetMatchingService(kIOMainPortDefault, ["IOPropertyExistsMatch": "CurrentLux"] as CFDictionary)
        }
        if let value = IORegistry.number(lightSensor, "CurrentLux") { return value }
        if lightSensor != 0 {
            IOObjectRelease(lightSensor)
            lightSensor = 0
        }
        return nil
    }

    /// Read once and cached: the panel does not change while the app runs.
    private func panel() -> String? {
        if panelIDRead { return panelID }
        let entry = PanelFramebuffer.entry()
        defer { if entry != 0 { IOObjectRelease(entry) } }
        guard entry != 0 else { return nil }
        if let attributes = IORegistry.property(entry, "DisplayAttributes") as? [String: Any] {
            panelID = DisplayFormat.panelIDText(attributes)
        }
        panelIDRead = true
        return panelID
    }

    func discover() -> [MetricDescriptor] {
        var out: [MetricDescriptor] = []
        if lux() != nil {
            out.append(.leaf("display.ambientLux", "Ambient light", short: "LUX", unit: .lux,
                             source: .undocumentedKey("IORegistry entry with CurrentLux (ambient light sensor)"),
                             maxDemand: .live, range: 0...2000, digits: 0, history: true))
        }
        if panel() != nil {
            out.append(.leaf("display.panelID", "Panel maker", short: "PNL", unit: .none,
                             source: .undocumentedKey("IORegistry IOMobileFramebufferShim.DisplayAttributes.ProductAttributes"),
                             maxDemand: .event, note: "Manufacturer IDs of the built-in panel; serial omitted"))
        }
        return out
    }

    func sample() -> [MetricReading] {
        let now = Date()
        var out: [MetricReading] = []
        if let lux = lux(), lux >= 0 { out.append(.number("display.ambientLux", lux, at: now)) }
        if let id = panel() { out.append(.text("display.panelID", id, at: now)) }
        return out
    }
}
