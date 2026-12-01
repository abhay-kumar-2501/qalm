import Foundation
import QalmCore

/// Boot time, time since boot and awake time (spec 4.5 "Time awake", class P).
/// `uptime` is wall-clock seconds since `kern.boottime` (includes sleep); `awakeTime` is
/// `ProcessInfo.systemUptime` (excludes sleep). Both are shown.
final class SystemUptimeProbe: SensorProbe, @unchecked Sendable {
    static let id = "system.uptime"
    static let isUndocumented = false
    static let title = "Boot time and uptime"
    static let metricIDs: [MetricID] = ["system.bootTime", "system.uptime", "system.awakeTime"]

    func discover() -> [MetricDescriptor] {
        guard Sysctl.date("kern.boottime") != nil else { return [] }
        return [
            .leaf("system.bootTime", "Last boot", short: "BOOT", unit: .none,
                  source: .publicAPI("sysctl kern.boottime"), maxDemand: .live),
            .leaf("system.uptime", "Time since boot", short: "UP", unit: .seconds,
                  source: .publicAPI("sysctl kern.boottime"), maxDemand: .live,
                  note: "Wall clock since boot, sleep included"),
            .leaf("system.awakeTime", "Time awake", short: "AWKE", unit: .seconds,
                  source: .publicAPI("ProcessInfo.systemUptime"), maxDemand: .live,
                  note: "Since boot, sleep excluded"),
        ]
    }

    func sample() -> [MetricReading] {
        Self.read(boot: Sysctl.date("kern.boottime"), awake: ProcessInfo.processInfo.systemUptime)
    }

    static func read(boot: Date?, awake: TimeInterval, now: Date = Date()) -> [MetricReading] {
        var out: [MetricReading] = []
        if let boot {
            out.append(.text("system.bootTime", SensorDate.text(boot), at: now))
            out.append(.number("system.uptime", max(0, now.timeIntervalSince(boot).rounded()), at: now))
        }
        out.append(.number("system.awakeTime", max(0, awake.rounded()), at: now))
        return out
    }
}
