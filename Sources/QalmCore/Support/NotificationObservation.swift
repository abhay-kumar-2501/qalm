import Foundation

public extension NotificationCenter {
    /// Runs `handler` on the main actor each time `name` is posted, until the token is cancelled or released.
    @MainActor func observeOnMain(_ name: Notification.Name,
                                  _ handler: @escaping @MainActor () -> Void) -> ObservationToken {
        nonisolated(unsafe) let observer = addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
        nonisolated(unsafe) let center = self
        return ObservationToken { center.removeObserver(observer) }
    }
}
