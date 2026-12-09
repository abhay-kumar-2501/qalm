import AppKit
import IOKit.ps

public enum PowerSource: Sendable { case ac, battery }

@MainActor public protocol PowerStateProviding: AnyObject {
    var source: PowerSource { get }
    var isLowPowerMode: Bool { get }
    var isScreenAsleepOrLocked: Bool { get }
    /// `ProcessInfo.thermalState`, notification-driven (v2, spec 3.6): samplers back off at `.serious`.
    var thermalState: ProcessInfo.ThermalState { get }
    /// True when the only display is the built-in one (v2, spec 3.6).
    var isOnBuiltInDisplayOnly: Bool { get }
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken   // notification-driven
}

public extension PowerStateProviding {
    /// Defaults so v1 fakes keep compiling; `PowerState` implements both.
    var thermalState: ProcessInfo.ThermalState { .nominal }
    var isOnBuiltInDisplayOnly: Bool { true }
}

/// Power source, Low Power Mode and screen sleep/lock, all notification-driven:
/// `IOPSNotificationCreateRunLoopSource`, `NSProcessInfoPowerStateDidChange`, NSWorkspace
/// screen-sleep, system-sleep and session notifications, and the `com.apple.screenIsLocked` /
/// `com.apple.screenIsUnlocked` and `com.apple.screensaver.didstart` / `didstop` distributed notifications, `ProcessInfo.thermalStateDidChangeNotification`
/// and `NSApplication.didChangeScreenParametersNotification`. No polling.
@MainActor public final class PowerState: PowerStateProviding {
    public private(set) var source: PowerSource = .ac
    public private(set) var isLowPowerMode = false
    public private(set) var thermalState: ProcessInfo.ThermalState = .nominal
    public private(set) var isOnBuiltInDisplayOnly = true
    public var isScreenAsleepOrLocked: Bool { screensAsleep || systemAsleep || locked || sessionInactive || screenSaverActive }

    /// The screen saver's distributed notifications (it may run without locking the screen).
    public nonisolated static let screenSaverDidStart = "com.apple.screensaver.didstart"
    public nonisolated static let screenSaverDidStop = "com.apple.screensaver.didstop"

    private var screensAsleep = false
    private var systemAsleep = false
    private var locked = false
    private var sessionInactive = false
    private var screenSaverActive = false
    private let observers = ObserverList<() -> Void>()
    private var tokens: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    /// Released with `self`, which removes the IOPS run loop source (see `PowerSourceNotification`).
    private var powerSourceNotification: PowerSourceNotification?
    var powerSourceRunLoopSourceForTesting: CFRunLoopSource? { powerSourceNotification?.source }

    public init() {
        source = Self.readPowerSource()
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        thermalState = ProcessInfo.processInfo.thermalState
        isOnBuiltInDisplayOnly = Self.readBuiltInOnly()
        installObservers()
    }

    public func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        observers.add(onChange)
    }

    private func notify() {
        observers.all.forEach { $0() }
    }

    private func update(_ change: () -> Void) {
        let before = (source, isLowPowerMode, isScreenAsleepOrLocked, thermalState, isOnBuiltInDisplayOnly)
        change()
        if before != (source, isLowPowerMode, isScreenAsleepOrLocked, thermalState, isOnBuiltInDisplayOnly) { notify() }
    }

    private nonisolated static func readPowerSource() -> PowerSource {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else {
            return .ac
        }
        return type == kIOPMBatteryPowerKey ? .battery : .ac
    }

    /// True when every online display is built in (`CGDisplayIsBuiltin`).
    private static func readBuiltInOnly() -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return true }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return true }
        return ids.prefix(Int(count)).allSatisfy { CGDisplayIsBuiltin($0) != 0 }
    }

    fileprivate func powerSourceChanged() {
        update { source = Self.readPowerSource() }
    }

    private func installObservers() {
        // Power source (IOKit).
        powerSourceNotification = PowerSourceNotification { [weak self] in self?.powerSourceChanged() }

        // Low Power Mode.
        add(NotificationCenter.default, Notification.Name.NSProcessInfoPowerStateDidChange) { me in
            me.update { me.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }

        // Thermal state and displays (v2).
        add(NotificationCenter.default, ProcessInfo.thermalStateDidChangeNotification) { me in
            me.update { me.thermalState = ProcessInfo.processInfo.thermalState }
        }
        add(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification) { me in
            me.update { me.isOnBuiltInDisplayOnly = Self.readBuiltInOnly() }
        }

        // Screens, system sleep and fast user switching.
        let ws = NSWorkspace.shared.notificationCenter
        add(ws, NSWorkspace.screensDidSleepNotification) { me in me.update { me.screensAsleep = true } }
        add(ws, NSWorkspace.screensDidWakeNotification) { me in me.update { me.screensAsleep = false } }
        add(ws, NSWorkspace.willSleepNotification) { me in me.update { me.systemAsleep = true } }
        add(ws, NSWorkspace.didWakeNotification) { me in
            me.update { me.systemAsleep = false; me.source = Self.readPowerSource() }
        }
        add(ws, NSWorkspace.sessionDidResignActiveNotification) { me in me.update { me.sessionInactive = true } }
        add(ws, NSWorkspace.sessionDidBecomeActiveNotification) { me in me.update { me.sessionInactive = false } }

        // Screen lock.
        let dnc = DistributedNotificationCenter.default()
        add(dnc, Notification.Name("com.apple.screenIsLocked")) { me in me.update { me.locked = true } }
        add(dnc, Notification.Name("com.apple.screenIsUnlocked")) { me in me.update { me.locked = false } }

        // Screen saver: counts as asleep, so the Island orders out and live work stops as for a lock.
        add(dnc, Notification.Name(Self.screenSaverDidStart)) { me in me.screenSaverChanged(active: true) }
        add(dnc, Notification.Name(Self.screenSaverDidStop)) { me in me.screenSaverChanged(active: false) }
    }

    /// The screen saver started or stopped (what its notifications call; tests call it directly).
    func screenSaverChanged(active: Bool) { update { screenSaverActive = active } }

    private func add(_ center: NotificationCenter, _ name: Notification.Name,
                     _ handler: @escaping @MainActor (PowerState) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                handler(self)
            }
        }
        tokens.append((center, token))
    }
}
