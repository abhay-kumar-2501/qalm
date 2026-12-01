import Foundation
import IOKit
import QalmCore

/// SSD model and firmware revision, read once from the storage controller's registry entry
/// (spec 4.5 "Storage", class U). The drive serial number is never read.
final class StorageIdentityProbe: SensorProbe, @unchecked Sendable {
    static let id = "storage.identity"
    static let isUndocumented = true
    static let title = "SSD model and firmware"
    static let metricIDs: [MetricID] = ["storage.model", "storage.firmware"]

    /// Controller classes that carry "Model Number" and "Firmware Revision".
    static let controllerClasses = ["AppleANS3CGv2Controller", "AppleANS3Controller", "AppleANS2Controller"]

    func discover() -> [MetricDescriptor] {
        let identity = Self.read()
        let src = MetricSource.undocumentedKey("IORegistry \(Self.controllerClasses[0]) Model Number, Firmware Revision")
        var out: [MetricDescriptor] = []
        if identity.model != nil {
            out.append(.leaf("storage.model", "SSD model", short: "MDL", unit: .none, source: src, maxDemand: .event))
        }
        if identity.firmware != nil {
            out.append(.leaf("storage.firmware", "SSD firmware", short: "FW", unit: .none, source: src, maxDemand: .event))
        }
        return out
    }

    func sample() -> [MetricReading] {
        let identity = Self.read()
        var out: [MetricReading] = []
        if let model = identity.model { out.append(.text("storage.model", model)) }
        if let firmware = identity.firmware { out.append(.text("storage.firmware", firmware)) }
        return out
    }

    /// Registry values may be strings or NUL-padded data; both end up trimmed. Empty counts as missing.
    static func clean(_ value: Any?) -> String? {
        let raw: String?
        if let s = value as? String { raw = s }
        else if let d = value as? Data { raw = String(decoding: d.prefix { $0 != 0 }, as: UTF8.self) }
        else { raw = nil }
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)), !text.isEmpty else { return nil }
        return text
    }

    static func read() -> (model: String?, firmware: String?) {
        for name in controllerClasses {
            let service = IORegistry.first(className: name)
            guard service != 0 else { continue }
            defer { IOObjectRelease(service) }
            let model = clean(IORegistry.property(service, "Model Number"))
            let firmware = clean(IORegistry.property(service, "Firmware Revision"))
            if model != nil || firmware != nil { return (model, firmware) }
        }
        return (nil, nil)
    }
}
