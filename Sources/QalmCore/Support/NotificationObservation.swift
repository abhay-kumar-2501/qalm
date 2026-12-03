import Foundation

public enum NotificationObserving {
    /// Runs `handler` on the main actor each time `name` is posted, until the token is cancelled or released.
    @MainActor public static func onMain(_ center: NotificationCenter = .default, _ name: Notification.Name,
                                         _ handler: @escaping @MainActor () -> Void) -> ObservationToken {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
        nonisolated(unsafe) let box = observer
        return ObservationToken { center.removeObserver(box) }
    }
}
