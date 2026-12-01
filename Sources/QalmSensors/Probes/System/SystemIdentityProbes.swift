import Foundation
import IOKit
import QalmCore

/// Model, chip, macOS version and build (spec 4.5 "System" identity, class P). Read once.
/// `hw.model` and `machdep.cpu.brand_string` are documented sysctls; the version is `ProcessInfo`.
final class SystemIdentityProbe: SensorProbe, @unchecked Sendable {
    static let id = "system.identity"
    static let isUndocumented = false
    static let title = "Mac model, chip and macOS version"
    static let metricIDs: [MetricID] = ["system.model", "system.chip", "system.osVersion", "system.build"]

    func discover() -> [MetricDescriptor] {
        let current = Self.read()
        let sysctl = { (name: String) in MetricSource.publicAPI("sysctl \(name)") }
        var out: [MetricDescriptor] = []
        let all: [(MetricID, String, String, MetricSource)] = [
            ("system.model", "Model", "MODL", sysctl("hw.model")),
            ("system.chip", "Chip", "CHIP", sysctl("machdep.cpu.brand_string")),
            ("system.osVersion", "macOS version", "OS", .publicAPI("ProcessInfo.operatingSystemVersion")),
            ("system.build", "macOS build", "BLD", sysctl("kern.osversion")),
        ]
        for (id, title, short, source) in all where current.contains(where: { $0.id == id }) {
            out.append(.leaf(id, title, short: short, unit: .none, source: source, maxDemand: .event))
        }
        return out
    }

    func sample() -> [MetricReading] { Self.read() }

    static func read(now: Date = Date()) -> [MetricReading] {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return build(model: Sysctl.string("hw.model"), chip: Sysctl.string("machdep.cpu.brand_string"),
                     major: v.majorVersion, minor: v.minorVersion, patch: v.patchVersion,
                     build: Sysctl.string("kern.osversion"), now: now)
    }

    /// Pure assembly of the four leaves; a missing value is simply absent.
    static func build(model: String?, chip: String?, major: Int, minor: Int, patch: Int, build: String?,
                      now: Date = Date()) -> [MetricReading] {
        var out: [MetricReading] = []
        if let model, !model.isEmpty { out.append(.text("system.model", model, at: now)) }
        if let chip, !chip.isEmpty { out.append(.text("system.chip", chip, at: now)) }
        out.append(.text("system.osVersion", osVersionText(major: major, minor: minor, patch: patch), at: now))
        if let build, !build.isEmpty { out.append(.text("system.build", build, at: now)) }
        return out
    }

    /// "macOS 26.5.2"; the patch number is dropped when it is 0 ("macOS 26.5").
    static func osVersionText(major: Int, minor: Int, patch: Int) -> String {
        patch > 0 ? "macOS \(major).\(minor).\(patch)" : "macOS \(major).\(minor)"
    }
}

/// The serial number, masked. `sample()` NEVER reads it (privacy rule 6): the value comes from
/// `IOPlatformExpertDevice` only in `reveal(_:)`, when the user clicks "Reveal" in the drill-down
/// (`OnDemandRead.reveal`); the hub hands it to that caller and keeps nothing.
final class SystemSerialProbe: SensorProbe, @unchecked Sendable {
    static let id = "system.serialMask"
    static let isUndocumented = true
    static let title = "Serial number (masked)"
    static let metricIDs: [MetricID] = ["system.serial"]

    static let mask = "•••••••••• (hidden)"

    func discover() -> [MetricDescriptor] {
        [.leaf("system.serial", "Serial number", short: "S/N", unit: .none,
               source: .undocumentedKey("IOPlatformExpertDevice.IOPlatformSerialNumber"), maxDemand: .event,
               identifying: true, note: "Reveal in the drill-down")]
    }

    var onDemand: [MetricID: OnDemandRead] { ["system.serial": .reveal] }

    func sample() -> [MetricReading] { [.text("system.serial", Self.mask)] }

    /// One registry read (public IOKit calls; the key itself is undocumented). Stateless.
    func reveal(_ id: MetricID) -> MetricReading? {
        guard id == "system.serial" else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "IOPlatformSerialNumber" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String, !value.isEmpty else { return nil }
        return .text("system.serial", value)
    }
}
