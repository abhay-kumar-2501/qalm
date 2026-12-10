import Foundation
import Synchronization

/// A lane for slow reads (Accessibility calls to another app, which can hang until a timeout):
/// one read in flight, plus at most the newest request waiting. A request that arrives while one
/// waits replaces it, and the replaced request's completion hears `.superseded` (it never ran).
/// So a hung app delays the next read by one timeout, never by a queue of them, and the read that
/// finally runs is for the latest question. The work always runs on `background`, never on main.
final class IslandLatestReadLane<Value: Sendable>: Sendable {
    enum Outcome: Sendable {
        case value(Value)
        /// A newer request took this one's place before it started.
        case superseded
    }

    typealias Completion = @MainActor @Sendable (Outcome) -> Void

    private struct Request {
        let work: @Sendable () -> Value
        let completion: Completion
    }

    private let background: IslandBackground
    private let deliver: @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void
    /// `running`: a read is in flight (or about to be started). `waiting`: the newest request behind it.
    private let state = Mutex<(running: Bool, waiting: Request?)>((false, nil))

    /// `deliver` hands a completion to the main actor (tests pass one that hops with a task).
    init(background: IslandBackground,
         deliver: @escaping @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void = { work in
             if Thread.isMainThread {
                 MainActor.assumeIsolated { work() }
             } else {
                 DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
             }
         }) {
        self.background = background
        self.deliver = deliver
    }

    func submit(_ work: @escaping @Sendable () -> Value, completion: @escaping Completion) {
        let request = Request(work: work, completion: completion)
        let (start, replaced) = state.withLock { s -> (Bool, Request?) in
            if s.running {
                let old = s.waiting
                s.waiting = request
                return (false, old)
            }
            s.running = true
            return (true, nil)
        }
        if let replaced { finish(replaced, .superseded) }
        if start { run(request) }
    }

    private func run(_ request: Request) {
        background.perform { [self] in
            let value = request.work()
            finish(request, .value(value))
            let next = state.withLock { s -> Request? in
                let next = s.waiting
                s.waiting = nil
                if next == nil { s.running = false }
                return next
            }
            if let next { run(next) }
        }
    }

    private func finish(_ request: Request, _ outcome: Outcome) {
        deliver { request.completion(outcome) }
    }
}
