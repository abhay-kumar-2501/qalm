import Foundation

/// Where probe work runs: the serial queue "dev.qalm.sensors" in the app, inline in tests.
protocol SensorExecutor: Sendable {
    func run(_ work: @escaping @Sendable () -> Void)
}

struct SerialQueueExecutor: SensorExecutor {
    let queue: DispatchQueue
    func run(_ work: @escaping @Sendable () -> Void) { queue.async(execute: work) }
}

/// Runs work immediately on the calling thread (tests: everything stays on the main thread).
struct InlineExecutor: SensorExecutor {
    func run(_ work: @escaping @Sendable () -> Void) { work() }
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
        MainActor.assumeIsolated { body() }
    } else {
        DispatchQueue.main.async { MainActor.assumeIsolated { body() } }
    }
}

/// A monotonic clock in seconds, injectable for the overrun rule.
typealias SensorClock = @Sendable () -> TimeInterval

let monotonicClock: SensorClock = {
    TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
}
