import Foundation
import Synchronization

/// Where hub and probe work runs: serial queues in the app, inline in tests.
protocol SensorExecutor: Sendable {
    func run(_ work: @escaping @Sendable () -> Void)
    /// Runs one call into a probe. When `work` has not returned within `limit` seconds, `hung`
    /// runs instead (once) and the executor moves on without it: later work never waits behind a
    /// call that never returns. Executors without a watchdog (inline, plain queues) just run it.
    func run(limit: TimeInterval, _ work: @escaping @Sendable () -> Void, hung: @escaping @Sendable () -> Void)
}

extension SensorExecutor {
    func run(limit: TimeInterval, _ work: @escaping @Sendable () -> Void, hung: @escaping @Sendable () -> Void) {
        run(work)
    }
}

struct SerialQueueExecutor: SensorExecutor {
    let queue: DispatchQueue
    func run(_ work: @escaping @Sendable () -> Void) { queue.async(execute: work) }
}

/// Runs work immediately on the calling thread (tests: everything stays on the main thread).
struct InlineExecutor: SensorExecutor {
    func run(_ work: @escaping @Sendable () -> Void) { work() }
}

/// A serial lane for calls into probes, with a hang watchdog. Work runs in order on a private
/// serial queue. While a call with a limit runs, one one-shot timer is armed for its deadline
/// (none while the lane is idle or runs work without a limit). If the call is still running at
/// the deadline, the lane gives up on it: its `hung` handler runs, the stuck thread is left
/// behind, and everything still waiting moves to a fresh serial queue in the same order. A
/// probe stuck in the kernel (IOKit, SMC, HID, a pipe) can then cost one parked thread, never
/// the probes behind it.
final class WatchdogLane: SensorExecutor, @unchecked Sendable {
    private struct Job: Sendable {
        let id: UInt64
        let limit: TimeInterval?
        let work: @Sendable () -> Void
        let hung: (@Sendable () -> Void)?
    }

    private struct State {
        var queue: DispatchQueue
        /// Bumped when the lane gives up on a call: work queued on the old queue is skipped there.
        var generation = 0
        var pending: [Job] = []
        var running: (job: Job, deadline: DispatchTime?)?
        var nextID: UInt64 = 0
        var abandoned = 0
    }

    private let label: String
    private let qos: DispatchQoS
    private let state: Mutex<State>
    private let watchdog: any DispatchSourceTimer
    /// Each call given up on parks one thread for good. Past this many, the lane refuses new
    /// limited calls (their `hung` runs at once) instead of parking more.
    let maxAbandoned: Int

    init(label: String, qos: DispatchQoS = .utility, maxAbandoned: Int = 4) {
        self.label = label
        self.qos = qos
        self.maxAbandoned = maxAbandoned
        state = Mutex(State(queue: DispatchQueue(label: label, qos: qos)))
        watchdog = DispatchSource.makeTimerSource(queue: DispatchQueue(label: label + ".watchdog", qos: qos))
        watchdog.schedule(deadline: .distantFuture)
        watchdog.setEventHandler { [weak self] in self?.check() }
        watchdog.resume()
    }

    deinit { watchdog.cancel() }

    /// How many calls the lane gave up on (tests, Diagnostics).
    var abandonedCalls: Int { state.withLock { $0.abandoned } }

    func run(_ work: @escaping @Sendable () -> Void) {
        enqueue(limit: nil, work, hung: nil)
    }

    func run(limit: TimeInterval, _ work: @escaping @Sendable () -> Void, hung: @escaping @Sendable () -> Void) {
        enqueue(limit: limit, work, hung: hung)
    }

    private func enqueue(limit: TimeInterval?, _ work: @escaping @Sendable () -> Void, hung: (@Sendable () -> Void)?) {
        let accepted = state.withLock { s -> (DispatchQueue, Int)? in
            if limit != nil, s.abandoned >= maxAbandoned { return nil }   // full: park no more threads
            s.nextID += 1
            s.pending.append(Job(id: s.nextID, limit: limit, work: work, hung: hung))
            return (s.queue, s.generation)
        }
        guard let (queue, generation) = accepted else {
            if let hung { DispatchQueue.global(qos: qos.qosClass).async { hung() } }
            return
        }
        queue.async { [self] in next(generation) }
    }

    /// Runs on the lane's queue: one `next` is dispatched per queued job.
    private func next(_ generation: Int) {
        let job = state.withLock { s -> Job? in
            guard s.generation == generation, !s.pending.isEmpty else { return nil }
            let job = s.pending.removeFirst()
            let deadline = job.limit.map { DispatchTime.now() + $0 }
            s.running = (job, deadline)
            if let deadline { watchdog.schedule(deadline: deadline) }
            return job
        }
        guard let job else { return }
        job.work()
        state.withLock { s in
            guard s.generation == generation, s.running?.job.id == job.id else { return }   // given up on
            s.running = nil
            if job.limit != nil { watchdog.schedule(deadline: .distantFuture) }
        }
    }

    /// The watchdog fired: give up on the running call if it is past its deadline.
    private func check() {
        let outcome = state.withLock { s -> (hung: (@Sendable () -> Void)?, queue: DispatchQueue, generation: Int, moved: Int)? in
            guard let running = s.running, let deadline = running.deadline else { return nil }
            guard DispatchTime.now() >= deadline else {
                watchdog.schedule(deadline: deadline)
                return nil
            }
            s.running = nil
            s.generation += 1
            s.abandoned += 1
            s.queue = DispatchQueue(label: label, qos: qos)
            watchdog.schedule(deadline: .distantFuture)
            return (running.job.hung, s.queue, s.generation, s.pending.count)
        }
        guard let outcome else { return }
        for _ in 0..<outcome.moved {
            outcome.queue.async { [self] in next(outcome.generation) }
        }
        outcome.hung?()
    }
}

/// A repeating timer; `cancel()` stops it for good.
protocol SensorTimer: AnyObject, Sendable {
    func cancel()
}

/// Creates repeating timers whose handler runs through the executor. One timer per active tier.
protocol SensorTimerScheduling: Sendable {
    func repeating(interval: TimeInterval, leeway: TimeInterval,
                   _ fire: @escaping @Sendable () -> Void) -> any SensorTimer
}

/// `DispatchSourceTimer`s on the sensor queue, with leeway so wake-ups coalesce.
struct DispatchTimerScheduler: SensorTimerScheduling {
    let queue: DispatchQueue

    func repeating(interval: TimeInterval, leeway: TimeInterval,
                   _ fire: @escaping @Sendable () -> Void) -> any SensorTimer {
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + interval, repeating: interval,
                        leeway: .milliseconds(max(1, Int(leeway * 1000))))
        source.setEventHandler(handler: fire)
        source.resume()
        return DispatchSensorTimer(source)
    }

    private final class DispatchSensorTimer: SensorTimer, @unchecked Sendable {
        private let source: any DispatchSourceTimer
        private let lock = NSLock()
        private var cancelled = false
        init(_ source: any DispatchSourceTimer) { self.source = source }
        func cancel() {
            lock.lock(); defer { lock.unlock() }
            guard !cancelled else { return }
            cancelled = true
            source.cancel()
        }
        deinit { cancel() }
    }
}

/// Hops a batch to the main actor: synchronously when already on the main thread (tests with the
/// inline executor), otherwise one asynchronous hop per tick so SwiftUI invalidates once.
func onMain(_ body: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated { MainHopMeter.run(queuedAt: nil, body) }
    } else {
        let queuedAt = MainHopMeter.isOn ? MainHopMeter.now : nil
        DispatchQueue.main.async { MainActor.assumeIsolated { MainHopMeter.run(queuedAt: queuedAt, body) } }
    }
}

/// Tests only: times the hub's own work on the main thread, apart from the time a hop waited in
/// the main queue behind other code. Off (one flag read per hop) unless a test turns it on.
@MainActor enum MainHopMeter {
    struct Hop: Sendable {
        /// Seconds the hop waited in the main queue (other code on main); 0 for an inline hop.
        let waited: TimeInterval
        /// Seconds the hub's body ran on the main thread.
        let ran: TimeInterval
    }
    nonisolated static var isOn: Bool { state.withLock { $0.on } }
    nonisolated static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    nonisolated private static let state = Mutex((on: false, hops: [Hop]()))
    /// How long the hop now running waited in the main queue (read from a subscriber's callback).
    private(set) static var currentWait: TimeInterval = 0

    static func start() { state.withLock { $0 = (true, []) } }
    static func stop() -> [Hop] {
        state.withLock { s in
            defer { s = (false, []) }
            return s.hops
        }
    }

    static func run(queuedAt: TimeInterval?, _ body: @MainActor () -> Void) {
        guard isOn else { return body() }
        let started = now
        let saved = currentWait
        currentWait = queuedAt.map { started - $0 } ?? 0
        body()
        let hop = Hop(waited: currentWait, ran: now - started)
        currentWait = saved
        state.withLock { if $0.on { $0.hops.append(hop) } }
    }
}

/// A monotonic clock in seconds, injectable for the overrun rule.
typealias SensorClock = @Sendable () -> TimeInterval

let monotonicClock: SensorClock = {
    TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
}
