import CoreServices
import Foundation
import QalmCore

/// Whether qalm may send Apple events to a player (System Settings › Privacy & Security ›
/// Automation).
enum IslandAutomationStatus: Sendable, Equatable { case granted, denied, undetermined }

/// Reads, and on first need asks for, the Automation permission for one app.
protocol IslandAutomationPermission: Sendable {
    /// `ask`: show the system prompt when the user has not decided yet.
    func determine(bundleID: String, ask: Bool) async -> IslandAutomationStatus
}

/// Observes a player's distributed notification; the handler gets its "Player State" value
/// ("Playing", "Paused", "Stopped") when it carries one.
@MainActor protocol IslandPlayerNotifying {
    func observe(_ name: Notification.Name, _ handler: @escaping @MainActor (String?) -> Void) -> ObservationToken
}

// MARK: - Live

/// `AEDeterminePermissionToAutomateTarget` on its own background queue: with `ask` it waits for
/// the user's answer, which must never block the main thread or the AppleScript lane.
struct LiveIslandAutomationPermission: IslandAutomationPermission {
    private static let queue = DispatchQueue(label: "dev.qalm.island.automation", qos: .utility)

    func determine(bundleID: String, ask: Bool) async -> IslandAutomationStatus {
        await withCheckedContinuation { (continuation: CheckedContinuation<IslandAutomationStatus, Never>) in
            Self.queue.async { continuation.resume(returning: Self.status(bundleID: bundleID, ask: ask)) }
        }
    }

    private nonisolated static func status(bundleID: String, ask: Bool) -> IslandAutomationStatus {
        var target = AEAddressDesc()
        let created = bundleID.withCString { ptr -> OSErr in
            AECreateDesc(DescType(typeApplicationBundleID), ptr, strlen(ptr), &target)
        }
        guard created == noErr else { return .undetermined }
        defer { AEDisposeDesc(&target) }
        // A concrete event (get data), not wildcards: some macOS versions answer wildcards without prompting.
        let status = AEDeterminePermissionToAutomateTarget(&target, AEEventClass(kAECoreSuite), AEEventID(kAEGetData), ask)
        switch status {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        default: return .undetermined   // errAEEventWouldRequireUserConsent, procNotFound, ...
        }
    }
}

/// `DistributedNotificationCenter`, delivered at once even while qalm is in the background (an
/// agent app is almost never active, and the default suspension behavior would hold them).
struct LiveIslandPlayerNotifications: IslandPlayerNotifying {
    func observe(_ name: Notification.Name, _ handler: @escaping @MainActor (String?) -> Void) -> ObservationToken {
        let receiver = Receiver(handler)
        DistributedNotificationCenter.default().addObserver(receiver, selector: #selector(Receiver.received(_:)), name: name,
                                                            object: nil, suspensionBehavior: .deliverImmediately)
        let box = UncheckedReceiver(receiver)
        return ObservationToken { DistributedNotificationCenter.default().removeObserver(box.receiver) }
    }

    private final class Receiver: NSObject {
        let handler: @MainActor (String?) -> Void
        init(_ handler: @escaping @MainActor (String?) -> Void) { self.handler = handler }

        @objc func received(_ notification: Notification) {
            let state = notification.userInfo?["Player State"] as? String
            if Thread.isMainThread {
                MainActor.assumeIsolated { handler(state) }
            } else {
                let handler = UncheckedHandler(handler)
                DispatchQueue.main.async { handler.call(state) }
            }
        }
    }

    private final class UncheckedReceiver: @unchecked Sendable {
        let receiver: Receiver
        init(_ receiver: Receiver) { self.receiver = receiver }
    }

    private final class UncheckedHandler: @unchecked Sendable {
        let handler: @MainActor (String?) -> Void
        init(_ handler: @escaping @MainActor (String?) -> Void) { self.handler = handler }
        func call(_ state: String?) { MainActor.assumeIsolated { handler(state) } }
    }
}
