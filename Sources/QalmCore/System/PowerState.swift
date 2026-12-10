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

/// What the system says right now about the screen (not what the notifications said).
public struct SystemScreenSnapshot: Equatable, Sendable {
    public var screenLocked: Bool
    public var onConsole: Bool
    public var displaysAsleep: Bool
    public var screenSaverRunning: Bool

    public init(screenLocked: Bool = false, onConsole: Bool = true, displaysAsleep: Bool = false,
                screenSaverRunning: Bool = false) {
        self.screenLocked = screenLocked
        self.onConsole = onConsole
        self.displaysAsleep = displaysAsleep
        self.screenSaverRunning = screenSaverRunning
    }
}

/// Reads the real screen state. A small seam so tests never touch the session or the displays.
@MainActor public protocol SystemScreenReading: AnyObject {
    func read() -> SystemScreenSnapshot
}

/// The live reader: the login session dictionary, the main display and the screen saver engine.
@MainActor public final class LiveSystemScreenReader: SystemScreenReading {
    public init() {}

    public func read() -> SystemScreenSnapshot {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let locked = (session?["CGSSessionScreenIsLocked"] as? Bool) ?? false
        let onConsole = (session?[kCGSessionOnConsoleKey as String] as? Bool) ?? true
        let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let saver = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenSaver.Engine").isEmpty
        return SystemScreenSnapshot(screenLocked: locked, onConsole: onConsole, displaysAsleep: asleep,
                                    screenSaverRunning: saver)
    }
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
    /// The notification flags are only hints: while they say "asleep or locked" the answer is
    /// re-read from the system at most once every `recheckInterval`, so one missed unlock or wake
    /// notification can never leave the screen stuck as locked.
    public var isScreenAsleepOrLocked: Bool {
        if flagsSayAsleepOrLocked, now() - lastSync >= Self.recheckInterval { reconcile() }
        return flagsSayAsleepOrLocked
    }

    private var flagsSayAsleepOrLocked: Bool {
        screensAsleep || systemAsleep || locked || sessionInactive || screenSaverActive
    }

    static let recheckInterval: Duration = .seconds(3)

    /// The screen saver's distributed notifications (it may run without locking the screen).
    public nonisolated static let screenSaverDidStart = "com.apple.screensaver.didstart"
    public nonisolated static let screenSaverDidStop = "com.apple.screensaver.didstop"

    private var screensAsleep = false
    private var systemAsleep = false
    private var locked = false
    private var sessionInactive = false
    private var screenSaverActive = false
    private let reader: any SystemScreenReading
    private let now: @MainActor () -> ContinuousClock.Instant
    private var lastSync: ContinuousClock.Instant
    private let appCenter: NotificationCenter
    private let workspaceCenter: NotificationCenter
    private let distributedCenter: NotificationCenter
    private let observers = ObserverList<() -> Void>()
    private var tokens: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    /// Released with `self`, which removes the IOPS run loop source (see `PowerSourceNotification`).
    private var powerSourceNotification: PowerSourceNotification?
    var powerSourceRunLoopSourceForTesting: CFRunLoopSource? { powerSourceNotification?.source }

    /// The centers and the reader are injectable so tests post their own notifications and never
    /// read the real session or displays.
    public init(reader: any SystemScreenReading = LiveSystemScreenReader(),
                now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
                appCenter: NotificationCenter = .default,
                workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
                distributedCenter: NotificationCenter = DistributedNotificationCenter.default()) {
        self.reader = reader
        self.now = now
        self.lastSync = now()
        self.appCenter = appCenter
        self.workspaceCenter = workspaceCenter
        self.distributedCenter = distributedCenter
        source = Self.readPowerSource()
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        thermalState = ProcessInfo.processInfo.thermalState
        isOnBuiltInDisplayOnly = Self.readBuiltInOnly()
        applyTruth(reader.read())
        installObservers()
    }

    public func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        observers.add(onChange)
    }

    private func notify() {
        observers.all.forEach { $0() }
    }

    private func update(_ change: () -> Void) {
        let before = (source, isLowPowerMode, flagsSayAsleepOrLocked, thermalState, isOnBuiltInDisplayOnly)
        change()
        if before != (source, isLowPowerMode, flagsSayAsleepOrLocked, thermalState, isOnBuiltInDisplayOnly) { notify() }
    }

    /// Re-derives the screen state from the system instead of trusting the flag history.
    /// Called on every "off" edge, on activation and on wake, and by the throttled re-check.
    func reconcile() {
        lastSync = now()
        let truth = reader.read()
        update { applyTruth(truth) }
    }

    private func applyTruth(_ truth: SystemScreenSnapshot) {
        locked = truth.screenLocked
        sessionInactive = !truth.onConsole
        screensAsleep = truth.displaysAsleep
        screenSaverActive = truth.screenSaverRunning
        systemAsleep = false   // this code is running, so the system is awake
    }

    /// An "on" edge (locked, asleep, saver started): trust it as a hint until the next re-check.
    private func hint(_ change: () -> Void) {
        lastSync = now()
        update(change)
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
        add(appCenter, NSApplication.didChangeScreenParametersNotification) { me in
            me.update { me.isOnBuiltInDisplayOnly = Self.readBuiltInOnly() }
        }
        // Activation: the user is here, so whatever the flags say, ask the system.
        add(appCenter, NSApplication.didBecomeActiveNotification) { me in me.reconcile() }

        // Screens, system sleep and fast user switching. Every "off" edge re-reads the real state.
        let ws = workspaceCenter
        add(ws, NSWorkspace.screensDidSleepNotification) { me in me.hint { me.screensAsleep = true } }
        add(ws, NSWorkspace.screensDidWakeNotification) { me in me.reconcile() }
        add(ws, NSWorkspace.willSleepNotification) { me in me.hint { me.systemAsleep = true } }
        add(ws, NSWorkspace.didWakeNotification) { me in
            me.update { me.source = Self.readPowerSource() }
            me.reconcile()
        }
        add(ws, NSWorkspace.sessionDidResignActiveNotification) { me in me.hint { me.sessionInactive = true } }
        add(ws, NSWorkspace.sessionDidBecomeActiveNotification) { me in me.reconcile() }
        add(ws, NSWorkspace.didActivateApplicationNotification) { me in me.reconcile() }

        // Screen lock.
        let dnc = distributedCenter
        add(dnc, Notification.Name("com.apple.screenIsLocked")) { me in me.hint { me.locked = true } }
        add(dnc, Notification.Name("com.apple.screenIsUnlocked")) { me in me.reconcile() }

        // Screen saver: counts as asleep, so the Island orders out and live work stops as for a lock.
        add(dnc, Notification.Name(Self.screenSaverDidStart)) { me in me.screenSaverChanged(active: true) }
        add(dnc, Notification.Name(Self.screenSaverDidStop)) { me in me.screenSaverChanged(active: false) }
    }

    /// The screen saver started or stopped (what its notifications call; tests call it directly).
    func screenSaverChanged(active: Bool) {
        if active { hint { screenSaverActive = true } } else {
            // The saver's engine may still be quitting, so its own stop notification wins over the read.
            lastSync = now()
            let truth = reader.read()
            update { applyTruth(truth); screenSaverActive = false }
        }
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
