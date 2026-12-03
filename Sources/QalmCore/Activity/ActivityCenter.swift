import Foundation

/// How much a one-shot may drift to let the system coalesce wake-ups.
public enum OneShotTolerance: Sendable {
    /// 10% of the delay: for work nobody watches the clock for.
    case relaxed
    /// At most half a second: for a deadline the user sees (a timer, a keep-awake end).
    case precise
}

/// Schedules one-shot callbacks. `ActivityCenter` uses it for transient lifetimes so tests can
/// drive time by hand.
@MainActor public protocol OneShotScheduling: AnyObject {
    /// Runs `body` once after `seconds`. Cancelling the token before then prevents it.
    func schedule(after seconds: Double, _ body: @escaping @MainActor () -> Void) -> ObservationToken
    /// As above, with a chosen tolerance. The default ignores it (fakes fire exactly on demand).
    func schedule(after seconds: Double, tolerance: OneShotTolerance,
                  _ body: @escaping @MainActor () -> Void) -> ObservationToken
}

public extension OneShotScheduling {
    func schedule(after seconds: Double, tolerance: OneShotTolerance,
                  _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        schedule(after: seconds, body)
    }
}

/// Main-run-loop one-shot timers: relaxed (10% tolerance) or precise (at most half a second, so
/// a one-hour timer never rings minutes late). Not counted in `ActiveTimers` (which counts
/// repeating timers only).
@MainActor public final class RunLoopScheduler: OneShotScheduling {
    public init() {}

    /// Largest slack a precise one-shot may take.
    public static let maxPreciseTolerance = 0.5

    public static func tolerance(for seconds: Double, _ mode: OneShotTolerance) -> Double {
        let relaxed = max(0.05, seconds * 0.1)
        return mode == .precise ? min(relaxed, maxPreciseTolerance) : relaxed
    }

    public func schedule(after seconds: Double, _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        schedule(after: seconds, tolerance: .relaxed, body)
    }

    public func schedule(after seconds: Double, tolerance: OneShotTolerance,
                         _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        let timer = Timer(timeInterval: max(0, seconds), repeats: false) { _ in
            MainActor.assumeIsolated { body() }
        }
        timer.tolerance = Self.tolerance(for: seconds, tolerance)
        RunLoop.main.add(timer, forMode: .common)
        nonisolated(unsafe) let unsafeTimer = timer
        return ObservationToken {
            performOnMain { unsafeTimer.invalidate() }
        }
    }
}

/// The activity bus (spec 3.4): Core's always-present `ActivityPosting`.
///
/// - `post` with an id already present replaces that activity in place (keeping its position)
///   and restarts a transient's clock; a transient ends itself when its time is up, which
///   observers see as `.expired(id:)` (an explicit `end(id:)` is `.ended(id:)`).
/// - With no observer attached (the Island is off) a post schedules nothing and keeps nothing,
///   except that an `ongoing` activity is remembered so an Island switched on later can show it.
///   No timers, no work: the zero-cost rule of section 12.
/// - Observers are told about every post and end, in order, on the main actor.
@MainActor public final class ActivityCenter: ActivityPosting {
    private var activities: [Activity] = []
    private var expiries: [String: ObservationToken] = [:]
    /// Visible surfaces by name (no echo, 6.4 rule 8).
    private var surfaces: [String: ActivityKind] = [:]
    private let observers = ObserverList<(ActivityEvent) -> Void>()
    private let scheduler: any OneShotScheduling

    public init(scheduler: any OneShotScheduling = RunLoopScheduler()) {
        self.scheduler = scheduler
        observers.onCountChange = { [weak self] count in
            if count == 0 { self?.dropTransients() }
        }
    }

    public var current: [Activity] { activities }

    /// Number of attached observers (Diagnostics: "activity listeners installed").
    public var observerCount: Int { observers.count }

    public func post(_ activity: Activity) {
        let listening = !observers.isEmpty
        if case .transient = activity.lifetime, !listening {
            // Nobody shows it, so nothing keeps it; a stale copy with the same id goes too.
            if activities.contains(where: { $0.id == activity.id }) { remove(activity.id, notify: false) }
            return
        }
        if let index = activities.firstIndex(where: { $0.id == activity.id }) {
            activities[index] = activity
        } else {
            activities.append(activity)
        }
        expiries.removeValue(forKey: activity.id)?.cancel()
        if case .transient(let seconds) = activity.lifetime {
            let id = activity.id
            expiries[id] = scheduler.schedule(after: seconds) { [weak self] in
                self?.expire(id)
            }
        }
        if listening { observers.all.forEach { $0(.posted(activity)) } }
    }

    public func end(id: String) {
        remove(id, notify: true)
    }

    public func observe(_ onChange: @escaping @MainActor (ActivityEvent) -> Void) -> ObservationToken {
        observers.add(onChange)
    }

    /// Kept while nobody listens too (it is one small dictionary), so an Island switched on later
    /// starts with the right suppression.
    public func setSurface(_ surface: String, of kind: ActivityKind, visible: Bool) {
        let before = visibleSurfaces.contains(kind)
        if visible { surfaces[surface] = kind } else if surfaces[surface] == kind { surfaces.removeValue(forKey: surface) }
        let after = visibleSurfaces.contains(kind)
        guard before != after, !observers.isEmpty else { return }
        observers.all.forEach { $0(.surfaceChanged(kind, visible: after)) }
    }

    public var visibleSurfaces: Set<ActivityKind> { Set(surfaces.values) }

    private func expire(_ id: String) {
        expiries.removeValue(forKey: id)
        remove(id, notify: true, expired: true)
    }

    private func remove(_ id: String, notify: Bool, expired: Bool = false) {
        expiries.removeValue(forKey: id)?.cancel()
        guard let index = activities.firstIndex(where: { $0.id == id }) else { return }
        activities.remove(at: index)
        guard notify else { return }
        let event: ActivityEvent = expired ? .expired(id: id) : .ended(id: id)
        observers.all.forEach { $0(event) }
    }

    private func dropTransients() {
        for activity in activities {
            if case .transient = activity.lifetime { remove(activity.id, notify: false) }
        }
    }
}
