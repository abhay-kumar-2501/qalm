import AppKit
import IOKit.ps

public enum PowerSource: Sendable { case ac, battery }

@MainActor public protocol PowerStateProviding: AnyObject {
    var source: PowerSource { get }
    var isLowPowerMode: Bool { get }
    var isScreenAsleepOrLocked: Bool { get }
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken   // notification-driven
}

/// Power source, Low Power Mode and screen sleep/lock, all notification-driven:
/// `IOPSNotificationCreateRunLoopSource`, `NSProcessInfoPowerStateDidChange`, NSWorkspace
/// screen-sleep, system-sleep and session notifications, and the `com.apple.screenIsLocked` /
/// `com.apple.screenIsUnlocked` distributed notifications. No polling.
@MainActor public final class PowerState: PowerStateProviding {
    public private(set) var source: PowerSource = .ac
    public private(set) var isLowPowerMode = false
    public var isScreenAsleepOrLocked: Bool { screensAsleep || systemAsleep || locked || sessionInactive }

    private var screensAsleep = false
    private var systemAsleep = false
    private var locked = false
    private var sessionInactive = false
    private let observers = ObserverList<() -> Void>()
    private var tokens: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private var runLoopSource: CFRunLoopSource?

    public init() {
        source = Self.readPowerSource()
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        installObservers()
    }

    public func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        observers.add(onChange)
    }

    private func notify() {
        observers.all.forEach { $0() }
    }

    private func update(_ change: () -> Void) {
        let before = (source, isLowPowerMode, isScreenAsleepOrLocked)
        change()
        if before != (source, isLowPowerMode, isScreenAsleepOrLocked) { notify() }
    }

    private nonisolated static func readPowerSource() -> PowerSource {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else {
            return .ac
        }
        return type == kIOPMBatteryPowerKey ? .battery : .ac
    }

    fileprivate func powerSourceChanged() {
        update { source = Self.readPowerSource() }
    }

    private func installObservers() {
        // Power source (IOKit).
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let rls = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<PowerState>.fromOpaque(context).takeUnretainedValue().powerSourceChanged()
            }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), rls, .commonModes)
            runLoopSource = rls
        }

        // Low Power Mode.
        add(NotificationCenter.default, Notification.Name.NSProcessInfoPowerStateDidChange) { me in
            me.update { me.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled }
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
    }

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
