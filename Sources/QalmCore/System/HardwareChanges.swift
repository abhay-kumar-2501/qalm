import AppKit
import CoreMediaIO
import Foundation

/// A kind of hardware that can appear or go away while the app runs.
public enum HardwareChange: String, Sendable, CaseIterable {
    /// A display was connected, disconnected or reconfigured.
    case displays
    /// A camera was connected or disconnected.
    case cameras
}

/// "The hardware changed" hook: lets the sensor hub rediscover displays and cameras that appear
/// after launch. Notification-driven only (no polling); bursts are coalesced into one call.
@MainActor public protocol HardwareChangeObserving: AnyObject {
    /// `onChange` receives the kinds that changed since the last call. Cancel the token to stop.
    func observe(_ onChange: @escaping @MainActor (Set<HardwareChange>) -> Void) -> ObservationToken
}

/// Never reports a change (tests, sensors off).
@MainActor public final class NoHardwareChanges: HardwareChangeObserving {
    public init() {}
    public func observe(_ onChange: @escaping @MainActor (Set<HardwareChange>) -> Void) -> ObservationToken {
        ObservationToken {}
    }
}

/// The live hook: `NSApplication.didChangeScreenParametersNotification` for displays and a
/// CoreMediaIO listener on the system device list (`kCMIOHardwarePropertyDevices`) for cameras.
/// Both are installed only while somebody observes, and removed with the last token. Changes are
/// reported once the hardware has been quiet for `coalesce` (a dock connects several devices).
@MainActor public final class HardwareChangeMonitor: HardwareChangeObserving {
    private let center: NotificationCenter
    private let coalesce: Duration
    private let watchesCameras: Bool
    private var observers: [UInt64: @MainActor (Set<HardwareChange>) -> Void] = [:]
    private var nextID: UInt64 = 0
    private var screenToken: (any NSObjectProtocol)?
    private var cameraListener: CMIOObjectPropertyListenerBlock?
    private var pending: Set<HardwareChange> = []
    private var flushTask: Task<Void, Never>?

    /// `watchCameras: false` skips the CoreMediaIO listener (tests).
    public init(notificationCenter: NotificationCenter = .default, coalesce: Duration = .seconds(1),
                watchCameras: Bool = true) {
        self.center = notificationCenter
        self.coalesce = coalesce
        self.watchesCameras = watchCameras
    }

    /// Live observers (the listeners exist only while this is above 0).
    public var observerCount: Int { observers.count }
    public var isListening: Bool { screenToken != nil }

    public func observe(_ onChange: @escaping @MainActor (Set<HardwareChange>) -> Void) -> ObservationToken {
        nextID += 1
        let id = nextID
        observers[id] = onChange
        if observers.count == 1 { install() }
        return ObservationToken { [weak self] in
            performOnMain { self?.remove(id) }
        }
    }

    /// Records a change and reports it after the quiet period. Called by the listeners.
    func note(_ change: HardwareChange) {
        guard !observers.isEmpty else { return }
        pending.insert(change)
        flushTask?.cancel()
        let delay = coalesce
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func flush() {
        flushTask = nil
        let changes = pending
        pending = []
        guard !changes.isEmpty else { return }
        for key in observers.keys.sorted() { observers[key]?(changes) }
    }

    private func remove(_ id: UInt64) {
        guard observers.removeValue(forKey: id) != nil, observers.isEmpty else { return }
        uninstall()
    }

    private func install() {
        screenToken = center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                         object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.note(.displays) }
        }
        guard watchesCameras else { return }
        let listener: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.note(.cameras) }
        }
        var address = Self.devicesAddress
        if CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &address, .main, listener) == 0 {
            cameraListener = listener
        }
    }

    private func uninstall() {
        if let screenToken { center.removeObserver(screenToken) }
        screenToken = nil
        if let listener = cameraListener {
            var address = Self.devicesAddress
            _ = CMIOObjectRemovePropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &address, .main, listener)
        }
        cameraListener = nil
        flushTask?.cancel()
        flushTask = nil
        pending = []
    }

    private static var devicesAddress: CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }
}
