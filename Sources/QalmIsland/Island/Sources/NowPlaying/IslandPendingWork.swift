import Synchronization

/// Test hook: the asynchronous work the music details have started and not finished yet (reads,
/// permission checks, cover fetches and decodes, sends, stream lines on their way to the main
/// thread). Tests wait on it instead of on a clock: a wait ends when its condition holds or when
/// nothing is left in flight, so no result depends on how busy the machine or the main thread is.
/// Nil in the app: nothing is counted.
///
/// Each piece of work is counted from the moment it is started (synchronously, before its task
/// exists) to the moment its last effect has landed on the main thread. Work a test holds on
/// purpose (a fetch or send that waits for the test to release it) is `park`ed: it cannot finish
/// until the test acts, so it does not keep a wait going.
final class IslandPendingWork: Sendable {
    private struct State {
        var running = 0
        var parked = 0
        /// Bumped on every change, so a waiter never misses one.
        var version = 0
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    init() {}

    func begin() { update { $0.running += 1 } }
    func end() { update { $0.running -= 1 } }
    /// Work in flight now waits for the test itself.
    func park() { update { $0.parked += 1 } }
    /// The test released held work: it counts as in flight again until it ends.
    func unpark() { update { $0.parked -= 1 } }

    /// Nothing in flight that could still change anything without the test acting.
    var isQuiet: Bool { state.withLock { $0.running - $0.parked <= 0 } }
    var version: Int { state.withLock { $0.version } }

    /// Returns after the next change once `version` was read (at once if one already happened).
    func changed(since version: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now = state.withLock { s -> Bool in
                guard s.version == version else { return true }
                s.waiters.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    private func update(_ change: (inout State) -> Void) {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            change(&s)
            s.version += 1
            defer { s.waiters = [] }
            return s.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

extension Optional where Wrapped == IslandPendingWork {
    /// A main-actor task counted as in flight from now until its body has returned.
    @MainActor @discardableResult
    func task(_ body: sending @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let work = self
        work?.begin()
        return Task { @MainActor in
            await body()
            work?.end()
        }
    }
}
