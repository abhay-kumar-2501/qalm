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

/// Observes a player's distributed notification.
@MainActor protocol IslandPlayerNotifying {
    func observe(_ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) -> ObservationToken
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
        let status = AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
        switch status {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        default: return .undetermined   // errAEEventWouldRequireUserConsent, procNotFound, ...
        }
    }
}

/// `DistributedNotificationCenter`, delivered on the main queue.
struct LiveIslandPlayerNotifications: IslandPlayerNotifying {
    func observe(_ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) -> ObservationToken {
        let center = DistributedNotificationCenter.default()
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
        let box = UncheckedObserver(observer)
        return ObservationToken { DistributedNotificationCenter.default().removeObserver(box.observer) }
    }

    private final class UncheckedObserver: @unchecked Sendable {
        let observer: NSObjectProtocol
        init(_ observer: NSObjectProtocol) { self.observer = observer }
    }
}
