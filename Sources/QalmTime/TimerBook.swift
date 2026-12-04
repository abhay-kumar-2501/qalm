import Foundation

/// One countdown. Running timers carry an absolute `end` date (so they survive relaunch and
/// sleep); a paused one carries `pausedRemaining` instead.
struct CountdownTimer: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String?
    /// Length in seconds, including any +1 min. Used for the progress ring and Restart.
    var total: Double
    var end: Date
    var pausedRemaining: Double?

    var isPaused: Bool { pausedRemaining != nil }
    var displayName: String { name ?? "Timer" }

    func remaining(at now: Date) -> Double {
        pausedRemaining ?? max(0, end.timeIntervalSince(now))
    }

    func fractionLeft(at now: Date) -> Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, remaining(at: now) / total))
    }
}

/// The stopwatch. While running, `started` is the moment elapsed time would have been zero
/// (shifted on resume), so `.stopwatch(since: started)` shows the right value without any tick.
struct Stopwatch: Codable, Equatable, Sendable {
    /// At most this many laps are kept.
    static let maxLaps = 99

    var started: Date
    var pausedElapsed: Double?
    /// Cumulative elapsed seconds at each lap, oldest first.
    var laps: [Double] = []

    var isPaused: Bool { pausedElapsed != nil }

    func elapsed(at now: Date) -> Double {
        pausedElapsed ?? max(0, now.timeIntervalSince(started))
    }

    /// When the current (live) lap began: `started` plus the last lap's elapsed time.
    var currentLapStart: Date { started.addingTimeInterval(laps.last ?? 0) }
}

extension Stopwatch {
    private enum CodingKeys: String, CodingKey { case started, pausedElapsed, laps }

    /// `laps` is optional in storage, so a `time.timers` written before laps existed still loads.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        started = try container.decode(Date.self, forKey: .started)
        pausedElapsed = try container.decodeIfPresent(Double.self, forKey: .pausedElapsed)
        laps = try container.decodeIfPresent([Double].self, forKey: .laps) ?? []
    }
}

/// A timer that just ran out, kept for Restart and +1 min on its finished activity.
struct FinishedTimer: Equatable, Sendable {
    var id: String
    var name: String?
    var total: Double
    var finishedWhileClosed: Bool
    /// When the timer ended, if it was noticed more than `TimeController.lateAfter` seconds late
    /// (the Mac was asleep). Then the messages say when it finished instead of "Time is up".
    var lateEnd: Date?
}

/// All timer state, as a pure value: up to five countdowns, one stopwatch, one Pomodoro.
/// Persisted whole under the setting `time.timers`.
struct TimerBook: Codable, Equatable, Sendable {
    static let maxTimers = 5

    var timers: [CountdownTimer] = []
    var stopwatch: Stopwatch?
    var pomodoro: PomodoroState?

    var isEmpty: Bool { timers.isEmpty && stopwatch == nil && pomodoro == nil }
    var isFull: Bool { timers.count >= Self.maxTimers }

    func timer(_ id: String) -> CountdownTimer? { timers.first { $0.id == id } }

    // MARK: Countdowns

    /// Starts a countdown. nil when five are already present or `seconds` is not positive.
    @discardableResult
    mutating func start(name: String?, seconds: Double, now: Date,
                        id: String = TimerBook.makeID()) -> CountdownTimer? {
        guard !isFull, seconds > 0, seconds.isFinite else { return nil }
        let timer = CountdownTimer(id: id, name: name, total: seconds,
                                   end: now.addingTimeInterval(seconds), pausedRemaining: nil)
        timers.append(timer)
        return timer
    }

    @discardableResult
    mutating func pause(_ id: String, now: Date) -> Bool {
        guard let i = timers.firstIndex(where: { $0.id == id }), !timers[i].isPaused else { return false }
        timers[i].pausedRemaining = timers[i].remaining(at: now)
        return true
    }

    @discardableResult
    mutating func resume(_ id: String, now: Date) -> Bool {
        guard let i = timers.firstIndex(where: { $0.id == id }), let left = timers[i].pausedRemaining else {
            return false
        }
        timers[i].end = now.addingTimeInterval(left)
        timers[i].pausedRemaining = nil
        return true
    }

    /// Adds a minute to a running or paused timer (and to its total).
    @discardableResult
    mutating func addMinute(_ id: String, now: Date) -> Bool {
        guard let i = timers.firstIndex(where: { $0.id == id }) else { return false }
        timers[i].total += 60
        if let left = timers[i].pausedRemaining {
            timers[i].pausedRemaining = left + 60
        } else {
            timers[i].end = timers[i].end.addingTimeInterval(60)
        }
        return true
    }

    @discardableResult
    mutating func cancel(_ id: String) -> Bool {
        let before = timers.count
        timers.removeAll { $0.id == id }
        return timers.count != before
    }

    @discardableResult
    mutating func cancelAll() -> Int {
        let count = timers.count
        timers.removeAll()
        return count
    }

    /// Starts the timer over from its full length, running.
    @discardableResult
    mutating func restart(_ id: String, now: Date) -> Bool {
        guard let i = timers.firstIndex(where: { $0.id == id }) else { return false }
        timers[i].end = now.addingTimeInterval(timers[i].total)
        timers[i].pausedRemaining = nil
        return true
    }

    /// The nearest end among running (not paused) timers.
    var nextDeadline: Date? {
        timers.filter { !$0.isPaused }.map(\.end).min()
    }

    /// Running timers whose end is at or before `now`, earliest first.
    func due(at now: Date) -> [CountdownTimer] {
        timers.filter { !$0.isPaused && $0.end <= now }.sorted { $0.end < $1.end }
    }

    /// Removes and returns what `due(at:)` lists, so each timer fires once.
    mutating func popDue(at now: Date) -> [CountdownTimer] {
        let due = due(at: now)
        guard !due.isEmpty else { return [] }
        let ids = Set(due.map(\.id))
        timers.removeAll { ids.contains($0.id) }
        return due
    }

    // MARK: Stopwatch

    mutating func startStopwatch(now: Date) {
        stopwatch = Stopwatch(started: now, pausedElapsed: nil)
    }

    @discardableResult
    mutating func pauseStopwatch(now: Date) -> Bool {
        guard var sw = stopwatch, !sw.isPaused else { return false }
        sw.pausedElapsed = sw.elapsed(at: now)
        stopwatch = sw
        return true
    }

    @discardableResult
    mutating func resumeStopwatch(now: Date) -> Bool {
        guard var sw = stopwatch, let elapsed = sw.pausedElapsed else { return false }
        sw.started = now.addingTimeInterval(-elapsed)
        sw.pausedElapsed = nil
        stopwatch = sw
        return true
    }

    /// Records a lap at the running stopwatch's elapsed time. False when there is no running
    /// stopwatch or it already holds `Stopwatch.maxLaps` laps.
    @discardableResult
    mutating func lapStopwatch(now: Date) -> Bool {
        guard var sw = stopwatch, !sw.isPaused, sw.laps.count < Stopwatch.maxLaps else { return false }
        sw.laps.append(sw.elapsed(at: now))
        stopwatch = sw
        return true
    }

    @discardableResult
    mutating func resetStopwatch() -> Bool {
        defer { stopwatch = nil }
        return stopwatch != nil
    }

    // MARK: Pomodoro

    mutating func startPomodoro(config: PomodoroConfig, now: Date) {
        pomodoro = PomodoroState.start(config: config, now: now)
    }

    @discardableResult
    mutating func stopPomodoro() -> Bool {
        defer { pomodoro = nil }
        return pomodoro != nil
    }

    // MARK: Time

    /// The earliest moment anything in the book needs attention.
    var nextDeadlineIncludingPomodoro: Date? {
        [nextDeadline, pomodoro?.end].compactMap { $0 }.min()
    }

    static func makeID() -> String {
        String(UUID().uuidString.prefix(8)).lowercased()
    }
}
