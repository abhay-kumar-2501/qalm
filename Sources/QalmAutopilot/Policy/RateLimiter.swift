import Foundation
import QalmCore

/// The rate limits of PRD 8.2, independent of grants: outward actions per task, per day and per
/// minute, and file operations per task before a second bulk preview. Pure arithmetic over the
/// times it is given; the engine owns one per process (per day spans tasks) and the counts
/// per task live on the task.
public struct RateLimits: Sendable, Equatable {
    public var outwardPerTask: Int
    public var outwardPerDay: Int
    public var outwardPerMinute: Int
    public var fileOpsPerTask: Int

    public init(outwardPerTask: Int = AutopilotRateLimits.outwardPerTask, outwardPerDay: Int = AutopilotRateLimits.outwardPerDay,
                outwardPerMinute: Int = AutopilotRateLimits.outwardPerMinute, fileOpsPerTask: Int = AutopilotRateLimits.fileOpsPerTask) {
        self.outwardPerTask = outwardPerTask
        self.outwardPerDay = outwardPerDay
        self.outwardPerMinute = outwardPerMinute
        self.fileOpsPerTask = fileOpsPerTask
    }

    /// From Settings, clamped to the pane's ranges.
    @MainActor public init(settings: any SettingsStoring) {
        self.init(outwardPerTask: settings.get(.autopilotOutwardPerTask).clamped(to: AutopilotRateLimits.outwardPerTaskRange),
                  outwardPerDay: settings.get(.autopilotOutwardPerDay).clamped(to: AutopilotRateLimits.outwardPerDayRange),
                  outwardPerMinute: settings.get(.autopilotOutwardPerMinute).clamped(to: AutopilotRateLimits.outwardPerMinuteRange),
                  fileOpsPerTask: settings.get(.autopilotFileOpsPerTask).clamped(to: AutopilotRateLimits.fileOpsPerTaskRange))
    }
}

/// What the limiter says about one call.
public enum RateDecision: Sendable, Equatable {
    case ok
    /// Too many outward actions in the last minute: wait this long, then go on.
    case wait(TimeInterval)
    /// Over the per-task or per-day outward limit: the user must allow this one (no grant can).
    case overLimit(String)
    /// The file operations of this task pass the bulk limit: a second bulk preview asks.
    case bulkPreview(String)
}

public struct RateLimiter: Sendable, Equatable {
    /// Outward actions in the last 24 hours, across tasks.
    public private(set) var outwardTimes: [Date] = []

    public init(outwardTimes: [Date] = []) { self.outwardTimes = outwardTimes }

    /// Checks one call. `outward` is the call's effect being outward; `fileOps` the items it acts
    /// on when it is a file operation (0 otherwise). `taskOutward` and `taskFileOps` are this
    /// task's counts so far, `fileOpsApproved` the file operations the user already allowed in
    /// bulk previews.
    public func check(outward: Bool, fileOps: Int, taskOutward: Int, taskFileOps: Int, fileOpsApproved: Int,
                      limits: RateLimits, now: Date) -> RateDecision {
        if outward {
            if taskOutward + 1 > limits.outwardPerTask {
                return .overLimit("This would be outward action \(taskOutward + 1) in this task; your limit is \(limits.outwardPerTask) per task.")
            }
            let today = outwardTimes.filter { now.timeIntervalSince($0) < 24 * 3600 }
            if today.count + 1 > limits.outwardPerDay {
                return .overLimit("This would be outward action \(today.count + 1) today; your limit is \(limits.outwardPerDay) a day.")
            }
            let lastMinute = today.filter { now.timeIntervalSince($0) < 60 }.sorted()
            if lastMinute.count + 1 > limits.outwardPerMinute, let oldest = lastMinute.first {
                return .wait(max(0.1, 60 - now.timeIntervalSince(oldest)))
            }
        }
        if fileOps > 0, taskFileOps + fileOps > fileOpsApproved + limits.fileOpsPerTask {
            return .bulkPreview("This task would pass \(taskFileOps + fileOps) file operations; past \(limits.fileOpsPerTask) a background task shows them to you again.")
        }
        return .ok
    }

    /// Records an outward action that ran.
    public mutating func recordOutward(at date: Date) {
        outwardTimes = outwardTimes.filter { date.timeIntervalSince($0) < 24 * 3600 }
        outwardTimes.append(date)
    }
}
