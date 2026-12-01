import Foundation
import IOKit.pwr_mgt
import QalmCore

/// Who keeps the Mac or the display awake: `IOPMCopyAssertionsByProcess` (spec 4.5 "Battery and
/// power", `power.assertions`, class P: declared in the public IOPMLib.h). About 0.5 ms.
final class PowerAssertionsProbe: SensorProbe, @unchecked Sendable {
    static let id = "power.assertions"
    static let isUndocumented = false
    static let title = "Sleep assertions (IOPMCopyAssertionsByProcess)"
    static let metricIDs: [MetricID] = ["power.assertions"]

    /// Assertion types that keep the display awake.
    static let displayTypes: Set<String> = [
        "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion", "InternalPreventDisplaySleep",
    ]
    /// Assertion types that keep the system awake.
    static let systemTypes: Set<String> = [
        "PreventUserIdleSystemSleep", "PreventSystemSleep", "NoIdleSleepAssertion", "InternalPreventSleep",
        "DenySystemSleep",
    ]

    func discover() -> [MetricDescriptor] {
        guard Self.copy() != nil else { return [] }
        return [.leaf("power.assertions", "Keeping the Mac awake", short: "AWAK", unit: .none,
                      source: .publicAPI("IOPMCopyAssertionsByProcess"), maxDemand: .live,
                      note: "Apps holding a power assertion that stops idle sleep of the display or the system")]
    }

    func sample() -> [MetricReading] {
        guard let byPID = Self.copy() else { return [] }
        return [.text("power.assertions", Self.summary(Array(byPID.values.joined())))]
    }

    private static func copy() -> [NSNumber: [[String: Any]]]? {
        var dict: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&dict) == kIOReturnSuccess,
              let d = dict?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return nil }
        return d
    }

    /// "Amphetamine (display, system) · powerd (display, system) · sharingd (system)", or
    /// "Nothing" when no app holds a display or system assertion. Only active assertions
    /// (`AssertLevel` 255) count; the assertion names, which can contain anything, are not shown.
    static func summary(_ assertions: [[String: Any]]) -> String {
        var holders: [String: Set<String>] = [:]
        for a in assertions {
            guard let type = a["AssertType"] as? String else { continue }
            if let level = (a["AssertLevel"] as? NSNumber)?.intValue, level == 0 { continue }
            let what: String
            if displayTypes.contains(type) { what = "display" } else if systemTypes.contains(type) { what = "system" } else { continue }
            let process = (a["Process Name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
            holders[process, default: []].insert(what)
        }
        guard !holders.isEmpty else { return "Nothing" }
        return holders.keys.sorted { $0.lowercased() < $1.lowercased() }
            .map { "\($0) (\(holders[$0]!.sorted().joined(separator: ", ")))" }
            .joined(separator: " · ")
    }
}
