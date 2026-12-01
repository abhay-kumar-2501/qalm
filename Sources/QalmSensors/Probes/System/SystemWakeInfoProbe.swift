import AppKit
import Foundation
import IOKit
import QalmCore

/// Last sleep, last wake, why it woke and why it slept (spec 4.5, class U).
/// `kern.sleeptime`, `kern.waketime`, `kern.wakereason` and the `IOPMrootDomain` key
/// `Last Sleep Reason` are not documented. Refreshed on `NSWorkspace.didWakeNotification`.
final class SystemWakeInfoProbe: SensorProbe, @unchecked Sendable {
    static let id = "system.wakeInfo"
    static let isUndocumented = true
    static let title = "Last sleep, wake and their reasons"
    static let metricIDs: [MetricID] = ["system.lastSleep", "system.lastWake", "system.wakeReason", "system.sleepReason"]

    private let observers = ObserverBag()
    var hasEvents: Bool { true }

    func discover() -> [MetricDescriptor] {
        var out: [MetricDescriptor] = []
        if Sysctl.date("kern.sleeptime") != nil {
            out.append(.leaf("system.lastSleep", "Last sleep", short: "SLP", unit: .none,
                             source: .undocumentedKey("sysctl kern.sleeptime"), maxDemand: .event))
        }
        if Sysctl.date("kern.waketime") != nil {
            out.append(.leaf("system.lastWake", "Last wake", short: "WAKE", unit: .none,
                             source: .undocumentedKey("sysctl kern.waketime"), maxDemand: .event))
        }
        if let raw = Sysctl.string("kern.wakereason"), !raw.isEmpty {
            out.append(.leaf("system.wakeReason", "Wake reason", short: "WRSN", unit: .none,
                             source: .undocumentedKey("sysctl kern.wakereason"), maxDemand: .event,
                             note: "Decoded from the raw kernel string, which is shown below it; meaning inferred"))
        }
        if Self.lastSleepReason() != nil {
            out.append(.leaf("system.sleepReason", "Sleep reason", short: "SRSN", unit: .none,
                             source: .undocumentedKey("IOPMrootDomain.Last Sleep Reason"), maxDemand: .event))
        }
        return out
    }

    func sample() -> [MetricReading] {
        Self.read(sleep: Sysctl.date("kern.sleeptime"), wake: Sysctl.date("kern.waketime"),
                  wakeReason: Sysctl.string("kern.wakereason"), sleepReason: Self.lastSleepReason())
    }

    static func read(sleep: Date?, wake: Date?, wakeReason: String?, sleepReason: String?,
                     now: Date = Date()) -> [MetricReading] {
        var out: [MetricReading] = []
        if let sleep { out.append(.text("system.lastSleep", SensorDate.text(sleep), at: now)) }
        if let wake { out.append(.text("system.lastWake", SensorDate.text(wake), at: now)) }
        if let wakeReason, let text = wakeReasonText(raw: wakeReason) { out.append(.text("system.wakeReason", text, at: now)) }
        if let sleepReason, !sleepReason.isEmpty { out.append(.text("system.sleepReason", sleepReason, at: now)) }
        return out
    }

    // MARK: Wake reason decoding

    /// Token (lower case) → plain words. Order is the order of the output. Meanings are inferred
    /// from the strings seen on this Mac and on public pmset logs.
    private static let table: [(match: @Sendable (String) -> Bool, words: String)] = [
        ({ $0 == "lid" || $0.contains("lidopen") }, "lid opened"),
        ({ $0.contains("multi-touch") || $0.contains("trackpad") }, "trackpad touched"),
        ({ $0.contains("keyboard") || $0.hasPrefix("kbd") }, "key pressed"),
        ({ $0.contains("pwrb") || $0.contains("power button") || $0.contains("powerbutton") }, "power button pressed"),
        ({ $0.hasPrefix("rtc") || $0.contains("alarm") }, "scheduled wake"),
        ({ $0.hasPrefix("arpt") || $0.contains("wlan") || $0.contains("wifi") }, "Wi-Fi activity"),
        ({ $0.hasPrefix("xhc") || $0.hasPrefix("ehc") || $0.contains("usb") }, "USB activity"),
        ({ $0.contains("bluetooth") || $0.hasPrefix("btle") }, "Bluetooth activity"),
        ({ $0.contains("acattach") || $0.contains("charger") || $0.contains("ac attach") }, "power adapter connected"),
    ]

    /// "lid opened, trackpad touched" for "smc.sysState.Wake(0x70070000) lid SMC.OutboxNotEmpty RTP.multi-touch";
    /// nil when there is nothing to show. Unknown strings are returned raw.
    static func wakeReasonText(raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let decoded = decodeWakeReason(trimmed)
        return decoded.isEmpty ? trimmed : "\(decoded)\nRaw: \(trimmed)"
    }

    static func decodeWakeReason(_ raw: String) -> String {
        let tokens = raw.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        var words: [String] = []
        for entry in table where tokens.contains(where: entry.match) && !words.contains(entry.words) {
            words.append(entry.words)
        }
        return words.joined(separator: ", ")
    }

    static func lastSleepReason() -> String? {
        let root = IORegistry.first(className: "IOPMrootDomain")
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistry.property(root, "Last Sleep Reason") as? String
    }

    // MARK: Events

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        let probe = self
        observers.add(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { _ in
            emit(probe.sample())
        }
    }

    func stopEvents() { observers.removeAll() }
}
