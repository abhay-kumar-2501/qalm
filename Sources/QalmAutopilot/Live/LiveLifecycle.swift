import AppKit
import Foundation

/// Screen lock and sleep notifications, observed only while a task is active (10A.4 Lifecycle).
@MainActor final class LiveLifecycle: LifecycleObserving {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    func start(onSleepOrLock: @escaping @MainActor () -> Void) {
        stop()
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let handler: @Sendable (Notification) -> Void = { _ in Task { @MainActor in onSleepOrLock() } }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            tokens.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main, using: handler)))
        }
        tokens.append((distributed, distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"),
                                                            object: nil, queue: .main, using: handler)))
    }

    func stop() {
        for (center, token) in tokens { center.removeObserver(token) }
        tokens.removeAll()
    }
}

/// The frontmost app and the one-time focus restore (10A.3).
@MainActor enum LiveFocus {
    static func frontmostBundleID() -> String? { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }

    /// Re-activates the user's app after a target app activated itself. This only gives focus
    /// back to where the user was; Autopilot never activates a target app.
    static func reactivate(_ bundleID: String) {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.activate()
    }
}
