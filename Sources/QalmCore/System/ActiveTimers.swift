import Foundation

/// Count of repeating run-loop timers qalm has scheduled and not yet invalidated (spec section 7:
/// the Diagnostics window shows it). Dispatch-source timers (the sensor hub, display brightness)
/// are not counted. Every `Timer` in qalm goes through `schedule`/`invalidate` so
/// the count stays accurate. Main-actor only, like every qalm timer.
@MainActor public enum ActiveTimers {
    public private(set) static var count = 0

    /// Schedules a repeating timer on the main run loop in `.common` mode, with tolerance.
    public static func schedule(interval: TimeInterval, tolerance: TimeInterval,
                                _ block: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { block() }
        }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        count += 1
        return timer
    }

    /// Invalidates a timer from `schedule`. Passing nil or an already invalid timer does nothing.
    public static func invalidate(_ timer: Timer?) {
        guard let timer, timer.isValid else { return }
        timer.invalidate()
        count -= 1
    }
}
