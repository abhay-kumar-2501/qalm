import AppKit
import Foundation
import Synchronization
import QalmCore

/// One entry of the app's own sleep and wake record.
struct SleepLogEntry: Sendable, Equatable {
    let date: Date
    let event: String
}

/// The last `capacity` sleep and wake notifications, oldest dropped first.
struct SleepLog: Sendable, Equatable {
    static let capacity = 50
    private(set) var entries: [SleepLogEntry] = []

    mutating func append(_ event: String, at date: Date) {
        entries.append(SleepLogEntry(date: date, event: event))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }

    /// Oldest first, one line each: "12-01 05:19:29 Woke".
    func text(timeZone: TimeZone = .current) -> String {
        guard !entries.isEmpty else { return "No sleep or wake events since launch" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return entries.map { "\(formatter.string(from: $0.date)) \($0.event)" }.joined(separator: "\n")
    }
}

/// Sleep state, screen lock and this app's own sleep record (spec 4.5 "Sleep and session", class P).
/// Public NSWorkspace notifications (willSleep/didWake, screensDidSleep/screensDidWake,
/// sessionDidResignActive/BecomeActive) plus the distributed `com.apple.screenIsLocked` and
/// `screenIsUnlocked`. Pure event probe: `sample()` only reports the tracked state.
final class SystemSleepSessionProbe: SensorProbe, @unchecked Sendable {
    static let id = "system.sleepSession"
    static let isUndocumented = false
    static let title = "Sleep, wake and screen lock"
    static let metricIDs: [MetricID] = ["system.sleepState", "system.sessionLocked", "system.sleepLog"]

    struct State: Sendable, Equatable {
        var systemAsleep = false
        var displayAsleep = false
        var screenLocked = false
        var sessionActive = true
        var log = SleepLog()

        var stateText: String { systemAsleep ? "Asleep" : displayAsleep ? "Display off" : "Awake" }
        var locked: Bool { screenLocked || !sessionActive }
    }

    private let state = Mutex(State())
    private let observers = ObserverBag()
    var hasEvents: Bool { true }

    func discover() -> [MetricDescriptor] {
        let ws = MetricSource.publicAPI("NSWorkspace sleep/wake notifications")
        return [
            .leaf("system.sleepState", "Sleep state", short: "SLP", unit: .none, source: ws, maxDemand: .event,
                  note: "Awake, Display off or Asleep, tracked since launch"),
            .leaf("system.sessionLocked", "Screen locked", short: "LOCK",  unit: .none,
                  source: .publicAPI("NSWorkspace session and com.apple.screenIsLocked notifications"),
                  maxDemand: .event, note: "Also true while another user's session is in front"),
            .leaf("system.sleepLog", "Sleep and wake log", short: "LOG", unit: .none, source: ws, maxDemand: .event,
                  note: "This app's own record since launch, last 50"),
        ]
    }

    func sample() -> [MetricReading] {
        let s = state.withLock { $0 }
        return Self.readings(s)
    }

    static func readings(_ s: State, now: Date = Date(), timeZone: TimeZone = .current) -> [MetricReading] {
        [.text("system.sleepState", s.stateText, at: now),
         .flag("system.sessionLocked", s.locked, at: now),
         .text("system.sleepLog", s.log.text(timeZone: timeZone), at: now)]
    }

    /// Applies one notification to the state; the label goes to the log when there is one.
    static func apply(_ change: Change, to s: inout State, at date: Date) {
        switch change {
        case .willSleep: s.systemAsleep = true; s.displayAsleep = true; s.log.append("Going to sleep", at: date)
        case .didWake: s.systemAsleep = false; s.displayAsleep = false; s.log.append("Woke", at: date)
        case .screensSleep: s.displayAsleep = true; s.log.append("Display off", at: date)
        case .screensWake: if !s.systemAsleep { s.displayAsleep = false }; s.log.append("Display on", at: date)
        case .sessionResign: s.sessionActive = false; s.log.append("Session inactive", at: date)
        case .sessionBecome: s.sessionActive = true; s.log.append("Session active", at: date)
        case .locked: s.screenLocked = true; s.log.append("Screen locked", at: date)
        case .unlocked: s.screenLocked = false; s.log.append("Screen unlocked", at: date)
        }
    }

    enum Change: Sendable { case willSleep, didWake, screensSleep, screensWake, sessionResign, sessionBecome, locked, unlocked }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let table: [(NotificationCenter, Notification.Name, Change)] = [
            (workspace, NSWorkspace.willSleepNotification, .willSleep),
            (workspace, NSWorkspace.didWakeNotification, .didWake),
            (workspace, NSWorkspace.screensDidSleepNotification, .screensSleep),
            (workspace, NSWorkspace.screensDidWakeNotification, .screensWake),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, .sessionResign),
            (workspace, NSWorkspace.sessionDidBecomeActiveNotification, .sessionBecome),
            (distributed, Notification.Name("com.apple.screenIsLocked"), .locked),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), .unlocked),
        ]
        for (center, name, change) in table {
            observers.add(center, name) { [self] _ in
                let now = Date()
                let snapshot = self.state.withLock { s in
                    Self.apply(change, to: &s, at: now)
                    return s
                }
                emit(Self.readings(snapshot, now: now))
            }
        }
    }

    func stopEvents() { observers.removeAll() }
}
