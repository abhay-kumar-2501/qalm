import Foundation
import UserNotifications

/// Fixed-text notifications (spec 4.8): Open only, counts the only variable, one thread per kind.
enum AutopilotNotice: String {
    case needsYou, finished

    func text(count: Int) -> (title: String, body: String) {
        switch self {
        case .needsYou: ("Autopilot needs you", count == 1 ? "1 task is waiting for an answer." : "\(count) tasks are waiting for an answer.")
        case .finished: (count == 1 ? "Autopilot finished a task" : "Autopilot finished \(count) tasks", "Open qalm for the receipt.")
        }
    }
}

/// Injectable so tests never touch `UNUserNotificationCenter`.
@MainActor protocol AutopilotNotifying: AnyObject {
    func post(_ notice: AutopilotNotice, count: Int)
}

/// Does nothing outside an app bundle (tests, `swift run`), where the notification centre would raise.
@MainActor final class AutopilotSystemNotifier: AutopilotNotifying {
    private var asked = false

    func post(_ notice: AutopilotNotice, count: Int) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let ask = !asked, text = notice.text(count: count)
        asked = true
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            if ask { _ = try? await center.requestAuthorization(options: [.alert]) }
            let content = UNMutableNotificationContent()
            (content.title, content.body, content.threadIdentifier) = (text.title, text.body, "qalm.autopilot.\(notice.rawValue)")
            try? await center.add(UNNotificationRequest(identifier: content.threadIdentifier, content: content, trigger: nil))
        }
    }
}
