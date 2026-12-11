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

/// One online display as the hub sees it: its ID and size. The set of these is what "the displays
/// changed" means, so a wake or a lid event that leaves the same displays does not count.
public struct DisplaySignature: Hashable, Sendable {
    public let id: UInt32
    public let width: Int
    public let height: Int

    public init(id: UInt32, width: Int, height: Int) {
        self.id = id
        self.width = width
        self.height = height
    }

    /// The online displays right now.
    @MainActor public static func current() -> Set<DisplaySignature> {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return Set(ids.prefix(Int(count)).map {
            DisplaySignature(id: $0, width: CGDisplayPixelsWide($0), height: CGDisplayPixelsHigh($0))
        })
    }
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

/// Adds and removes the CoreMediaIO listener on the system device list. `HardwareChangeMonitor` calls
/// both only on its own camera queue, never on the main thread: the first registration loads the
/// camera plug-ins, which can take a while.
public protocol CameraListenerRegistering: Sendable {
    /// True when the listener was added.
    func add(on queue: DispatchQueue, _ listener: @escaping CMIOObjectPropertyListenerBlock) -> Bool
    func remove(on queue: DispatchQueue, _ listener: @escaping CMIOObjectPropertyListenerBlock)
}

/// The real CoreMediaIO listener on `kCMIOHardwarePropertyDevices`.
public struct LiveCameraListenerRegistrar: CameraListenerRegistering {
    public init() {}

    private static var devicesAddress: CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    public func add(on queue: DispatchQueue, _ listener: @escaping CMIOObjectPropertyListenerBlock) -> Bool {
        var address = Self.devicesAddress
        return CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &address, queue, listener) == 0
    }

    public func remove(on queue: DispatchQueue, _ listener: @escaping CMIOObjectPropertyListenerBlock) {
        var address = Self.devicesAddress
        _ = CMIOObjectRemovePropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &address, queue, listener)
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
    private let displaySnapshot: @MainActor () -> Set<DisplaySignature>
    private let isAsleep: @MainActor () -> Bool
    private let workspaceCenter: NotificationCenter
    private var wakeTokens: [any NSObjectProtocol] = []
    /// The displays at the last report (or when listening began). A screen-parameters burst that
    /// leaves this set unchanged (wake, lid, Night Shift) is dropped.
    private var knownDisplays: Set<DisplaySignature> = []
    private var observers: [UInt64: @MainActor (Set<HardwareChange>) -> Void] = [:]
    private var nextID: UInt64 = 0
    private var screenToken: (any NSObjectProtocol)?
    /// The camera listener is added and removed on `cameraQueue` only, one after the other, so a
    /// removal can never run before (or during) its registration.
    private final class CameraListener: @unchecked Sendable {
        var block: CMIOObjectPropertyListenerBlock?   // set and read on the camera queue only
    }
    private let cameraQueue = DispatchQueue(label: "dev.qalm.hardware.camera-listener", qos: .utility)
    private let cameraRegistrar: any CameraListenerRegistering
    private var cameraListener: CameraListener?
    private var pending: Set<HardwareChange> = []
    private var flushTask: Task<Void, Never>?

    /// `watchCameras: false` skips the CoreMediaIO listener (tests).
    public init(notificationCenter: NotificationCenter = .default, coalesce: Duration = .seconds(1),
                watchCameras: Bool = true,
                displaySnapshot: @escaping @MainActor () -> Set<DisplaySignature> = { DisplaySignature.current() },
                isAsleep: @escaping @MainActor () -> Bool = { CGDisplayIsAsleep(CGMainDisplayID()) != 0 },
                workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
                cameraRegistrar: any CameraListenerRegistering = LiveCameraListenerRegistrar()) {
        self.cameraRegistrar = cameraRegistrar
        self.displaySnapshot = displaySnapshot
        self.isAsleep = isAsleep
        self.workspaceCenter = workspaceCenter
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

    func flush() {
        flushTask = nil
        var changes = pending
        pending = []
        if changes.contains(.displays) {
            // Displays drop offline and come back around sleep: compare on wake, not in between.
            if isAsleep() {
                pending.insert(.displays)
                changes.remove(.displays)
                guard !changes.isEmpty else { return }
                for key in observers.keys.sorted() { observers[key]?(changes) }
                return
            }
            let now = displaySnapshot()
            if now == knownDisplays { changes.remove(.displays) } else { knownDisplays = now }
        }
        guard !changes.isEmpty else { return }
        for key in observers.keys.sorted() { observers[key]?(changes) }
    }

    private func remove(_ id: UInt64) {
        guard observers.removeValue(forKey: id) != nil, observers.isEmpty else { return }
        uninstall()
    }

    private func install() {
        knownDisplays = displaySnapshot()
        screenToken = center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                         object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.note(.displays) }
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            wakeTokens.append(workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if self?.pending.contains(.displays) == true { self?.note(.displays) } }
            })
        }
        guard watchesCameras else { return }
        let holder = CameraListener()
        cameraListener = holder
        let queue = cameraQueue, registrar = cameraRegistrar
        queue.async { [weak self] in
            let listener: CMIOObjectPropertyListenerBlock = { _, _ in
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.note(.cameras) } }
            }
            if registrar.add(on: queue, listener) { holder.block = listener }
        }
    }

    private func uninstall() {
        if let screenToken { center.removeObserver(screenToken) }
        screenToken = nil
        wakeTokens.forEach { workspaceCenter.removeObserver($0) }
        wakeTokens = []
        if let holder = cameraListener {
            cameraListener = nil
            let queue = cameraQueue, registrar = cameraRegistrar
            queue.async {
                guard let block = holder.block else { return }
                holder.block = nil
                registrar.remove(on: queue, block)
            }
        }
        flushTask?.cancel()
        flushTask = nil
        pending = []
    }
}
