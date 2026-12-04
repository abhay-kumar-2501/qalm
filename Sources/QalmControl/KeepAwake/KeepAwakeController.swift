import Foundation
import QalmCore

/// Keep awake (spec 10.2): a system-sleep assertion, plus a display-sleep one when the screen
/// should stay on; released on toggle, on expiry, on `stop()` (quit), when the battery falls to
/// the floor while on battery, and by the kernel if qalm dies.
/// Expiry is one one-shot timer to the end date; the battery floor is checked on power
/// notifications only.
@MainActor final class KeepAwakeController {
    enum State: Equatable, Sendable {
        case off
        case on(display: Bool, until: Date?)

        var isOn: Bool { self != .off }
    }

    enum ReleaseReason: Equatable, Sendable { case user, expired, battery, stopped }

    enum StartResult: Equatable, Sendable {
        case started
        case alreadyPast
        case batteryLow(percent: Int)
        case failed
    }

    static let activityID = "control.keepAwake"
    static let assertionReason = "qalm keep awake"

    private(set) var state: State = .off
    private(set) var lastRelease: ReleaseReason?

    private let assertions: any PowerAssertionHolding
    private let battery: any BatteryMonitoring
    private let activities: any ActivityPosting
    private let scheduler: any OneShotScheduling
    private let now: @MainActor () -> Date
    private let batteryFloor: @MainActor () -> Int
    private var expiryToken: ObservationToken?
    private var batteryToken: ObservationToken?
    /// Called after every state change (menu checkmark, Settings).
    var onChange: (@MainActor () -> Void)?

    init(assertions: any PowerAssertionHolding, battery: any BatteryMonitoring,
         activities: any ActivityPosting, scheduler: any OneShotScheduling,
         now: @escaping @MainActor () -> Date = { Date() },
         batteryFloor: @escaping @MainActor () -> Int = { 15 }) {
        self.assertions = assertions
        self.battery = battery
        self.activities = activities
        self.scheduler = scheduler
        self.now = now
        self.batteryFloor = batteryFloor
    }

    var isOn: Bool { state.isOn }

    /// Holds the assertion until `until` (nil: until switched off). Replaces a running hold.
    @discardableResult func start(display: Bool, until: Date?) -> StartResult {
        if let until, until <= now() { return .alreadyPast }
        if let percent = batteryBelowFloor() { return .batteryLow(percent: percent) }
        guard assertions.acquire(display: display, reason: Self.assertionReason) else {
            release(.stopped)
            return .failed
        }
        state = .on(display: display, until: until)
        lastRelease = nil
        expiryToken?.cancel()
        expiryToken = nil
        if let until {
            expiryToken = scheduler.schedule(after: until.timeIntervalSince(now()), tolerance: .precise) { [weak self] in
                self?.checkExpiry()
            }
        }
        if batteryToken == nil {
            batteryToken = battery.observe { [weak self] in self?.checkBattery() }
        }
        postActivity()
        onChange?()
        return .started
    }

    /// `awake` with no argument while held switches it off; otherwise starts until switched off.
    @discardableResult func toggle(display: Bool) -> StartResult? {
        if isOn {
            release(.user)
            return nil
        }
        return start(display: display, until: nil)
    }

    func release(_ reason: ReleaseReason) {
        expiryToken?.cancel()
        expiryToken = nil
        batteryToken?.cancel()
        batteryToken = nil
        let wasOn = isOn || assertions.isHeld
        assertions.release()
        guard wasOn else { return }
        state = .off
        lastRelease = reason
        activities.end(id: Self.activityID)
        onChange?()
    }

    /// Re-checks the end date (after wake, when a timer may have been delayed by sleep).
    func reevaluate() {
        checkExpiry()
        checkBattery()
    }

    // MARK: Private

    private func checkExpiry() {
        guard case .on(_, let until?) = state else { return }
        let remaining = until.timeIntervalSince(now())
        if remaining <= 0.5 {
            release(.expired)
        } else {
            // Fired early (leeway) or woke from sleep before the end: wait for the rest.
            expiryToken?.cancel()
            expiryToken = scheduler.schedule(after: remaining, tolerance: .precise) { [weak self] in self?.checkExpiry() }
        }
    }

    private func checkBattery() {
        guard isOn, batteryBelowFloor() != nil else { return }
        release(.battery)
    }

    /// The charge when on battery at or below the floor, else nil.
    private func batteryBelowFloor() -> Int? {
        guard battery.isOnBattery, let percent = battery.percent, percent <= batteryFloor() else { return nil }
        return percent
    }

    private func postActivity() {
        guard case .on(let display, let until) = state else { return }
        let activity = Activity(
            id: Self.activityID, kind: .keepAwake, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: display ? "sun.max" : "cup.and.saucer", tint: .accent),
            readout: until.map { .countdown(until: $0) } ?? .text("Awake"),
            title: "Keep awake is on",
            subtitle: Self.describe(display: display, until: until),
            actions: [ActivityAction(id: "control.keepAwake.off", title: "Turn off", symbol: "xmark") { [weak self] in
                self?.release(.user)
            }])
        activities.post(activity)
    }

    /// "Screen stays on · until 17:00", "Screen can turn off · until you turn it off".
    static func describe(display: Bool, until: Date?) -> String {
        let screen = display ? "Screen stays on" : "Screen can turn off"
        let end = until.map { "until \($0.formatted(date: .omitted, time: .shortened))" } ?? "until you turn it off"
        return "\(screen) · \(end)"
    }
}
