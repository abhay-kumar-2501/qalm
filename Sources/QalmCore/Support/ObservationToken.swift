import Foundation
import Synchronization

/// Returned by every `observe…` / `suspend…` call. Keep it alive for as long as you want the
/// observation; `cancel()` or releasing the token ends it. Cancelling twice is harmless.
public final class ObservationToken: Sendable {
    private let onCancel: Mutex<(@Sendable () -> Void)?>

    /// `onCancel` runs exactly once, on whichever thread cancels or releases the token.
    public init(_ onCancel: @escaping @Sendable () -> Void) {
        self.onCancel = Mutex(onCancel)
    }

    public func cancel() {
        let action = onCancel.withLock { slot -> (@Sendable () -> Void)? in
            let current = slot
            slot = nil
            return current
        }
        action?()
    }

    public var isCancelled: Bool { onCancel.withLock { $0 == nil } }

    deinit { cancel() }
}

/// Runs `body` on the main actor: synchronously when already on the main thread, otherwise
/// asynchronously. Used by tokens, whose release can happen on any thread; features use it in
/// their own `ObservationToken` cancel closures instead of keeping a private copy.
public func performOnMain(_ body: @escaping @MainActor @Sendable () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated { body() }
    } else {
        Task { @MainActor in body() }
    }
}

/// A list of main-actor callbacks keyed by registration. Removing happens through the token.
@MainActor final class ObserverList<Handler> {
    private var handlers: [(id: UInt64, handler: Handler)] = []
    private var nextID: UInt64 = 0
    /// Called with the new count after every add or remove.
    var onCountChange: ((Int) -> Void)?

    init() {}

    func add(_ handler: Handler) -> ObservationToken {
        nextID += 1
        let id = nextID
        handlers.append((id, handler))
        onCountChange?(handlers.count)
        return ObservationToken { [weak self] in
            performOnMain { self?.remove(id) }
        }
    }

    private func remove(_ id: UInt64) {
        let before = handlers.count
        handlers.removeAll { $0.id == id }
        if handlers.count != before { onCountChange?(handlers.count) }
    }

    var all: [Handler] { handlers.map(\.handler) }
    var count: Int { handlers.count }
    var isEmpty: Bool { handlers.isEmpty }
}
