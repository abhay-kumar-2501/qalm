import Foundation
import UserNotifications

/// Fixed-text notifications (spec 4.8): Open only, counts the only variable, one thread per kind.
enum AutopilotNotice: String, CaseIterable {
    case needsYou, finished, paused

    /// The delegate is app-wide; only our own notices are ours to open.
    static func isOurs(_ identifier: String) -> Bool { identifier.hasPrefix("qalm.autopilot.") }

    func text(count: Int) -> (title: String, body: String) {
        switch self {
        case .needsYou: ("A task needs you", count == 1 ? "1 task is waiting for an answer." : "\(count) tasks are waiting for an answer.")
        case .paused: ("Tasks paused", "Your Mac is too hot or low on memory. They'll continue when it recovers.")
        case .finished: (count == 1 ? "A task finished" : "\(count) tasks finished", "Open qalm for the receipt.")
        }
    }
}

/// Injectable so tests never touch `UNUserNotificationCenter`.
@MainActor protocol AutopilotNotifying: AnyObject {
    func post(_ notice: AutopilotNotice, count: Int)
    func clear(_ notices: [AutopilotNotice])
}

/// Does nothing outside an app bundle (tests, `swift run`), where the notification centre would raise.
@MainActor final class AutopilotSystemNotifier: AutopilotNotifying {
    private var asked = false
    /// The user clicked a notice: show the task panel. The shell sets no notification delegate, so this class is it.
    var onOpen: @MainActor () -> Void = {}
    private lazy var delegate = ClickDelegate { [weak self] in self?.onOpen() }

    func post(_ notice: AutopilotNotice, count: Int) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let ask = !asked, text = notice.text(count: count)
        asked = true
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            center.delegate = delegate
            if ask { _ = try? await center.requestAuthorization(options: [.alert]) }
            let content = UNMutableNotificationContent()
            (content.title, content.body, content.threadIdentifier) = (text.title, text.body, "qalm.autopilot.\(notice.rawValue)")
            try? await center.add(UNNotificationRequest(identifier: content.threadIdentifier, content: content, trigger: nil))
        }
    }

    func clear(_ notices: [AutopilotNotice]) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: notices.map { "qalm.autopilot.\($0.rawValue)" })
    }
}

private final class ClickDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let open: @MainActor () -> Void
    init(_ open: @escaping @MainActor () -> Void) { self.open = open }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard AutopilotNotice.isOurs(response.notification.request.identifier) else { return }
        await open()
    }
}
