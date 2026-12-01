import Foundation
import QalmCore

/// The system's sleep, wake and dark-wake history from `/usr/bin/pmset -g log`, tailed to the last
/// ~30 lines (spec 4.5, class P (CLI)).
///
/// HIDDEN on this Mac: `pmset -g log` prints the whole power log (about 50 000 lines) and took
/// 5.5 to 12.3 s wall clock here (4 s of CPU), far over the 3 s budget, and the tool has no way to
/// ask for less. `discover()` therefore returns [] unless `isWithinBudget` is flipped after a
/// re-measure on a Mac with a short log. The parser is kept and unit-tested so the leaf can ship
/// later (for instance from a background read the shell triggers on "Load system sleep history").
final class SystemPowerLogProbe: SensorProbe, @unchecked Sendable {
    static let id = "system.powerLog"
    static let isUndocumented = false
    static let title = "System sleep and wake history (pmset)"
    static let metricIDs: [MetricID] = ["system.powerLog"]

    /// Measured 2026-12-01: 5.5 s and 12.3 s. Over the 3 s budget, so the leaf stays hidden.
    static let isWithinBudget = false
    static let tailLines = 30

    var budget: TimeInterval { 3 }
    var minimumInterval: TimeInterval { 600 }

    func discover() -> [MetricDescriptor] {
        guard Self.isWithinBudget, FileManager.default.isExecutableFile(atPath: "/usr/bin/pmset") else { return [] }
        return [.leaf("system.powerLog", "Sleep and wake history", short: "PLOG", unit: .none,
                      source: .commandLine("/usr/bin/pmset -g log"), maxDemand: .slow,
                      note: "Last \(Self.tailLines) sleep, wake and dark-wake lines of the system power log")]
    }

    func sample() -> [MetricReading] {
        guard Self.isWithinBudget, let out = CommandRunner.run("/usr/bin/pmset", ["-g", "log"], timeout: 2.8),
              let text = Self.tail(out) else { return [] }
        return [.text("system.powerLog", text)]
    }

    /// Keeps the lines whose type column is Sleep, Wake or DarkWake, collapses runs of spaces,
    /// cuts each line at 180 characters and returns the last `count`, oldest first. nil when none.
    static func tail(_ log: String, count: Int = tailLines) -> String? {
        let kept = log.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            // "2026-12-01 05:19:29 -0500 Wake    \tWake from Deep Idle ..."
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, parts[0].count == 10, parts[0].first?.isNumber == true else { return nil }
            let rest = parts[3].drop(while: { $0 == " " })
            let type = rest.prefix(while: { !$0.isWhitespace })
            guard type == "Sleep" || type == "Wake" || type == "DarkWake" else { return nil }
            let compact = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            return compact.count > 180 ? String(compact.prefix(179)) + "…" : compact
        }
        guard !kept.isEmpty else { return nil }
        return kept.suffix(count).joined(separator: "\n")
    }
}
