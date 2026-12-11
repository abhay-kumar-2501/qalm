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
/// `PowerState` calls it off the main thread.
public protocol SystemScreenReading: AnyObject, Sendable {
    func read() -> SystemScreenSnapshot
}

/// Runs a system read somewhere other than the main thread and hands the result back on it.
/// Results arrive in the order the reads were started. Tests run both steps inline.
public protocol OffMainRunning: Sendable {
    func run<T: Sendable>(_ work: @escaping @Sendable () -> T, deliver: @escaping @MainActor @Sendable (T) -> Void)
}

/// The live runner: one serial utility queue, results delivered on the main queue.
public final class LiveOffMainRunner: OffMainRunning {
    private let queue = DispatchQueue(label: "dev.qalm.power-state.reads", qos: .utility)
    public init() {}

    public func run<T: Sendable>(_ work: @escaping @Sendable () -> T, deliver: @escaping @MainActor @Sendable (T) -> Void) {
        queue.async {
            let value = work()
            DispatchQueue.main.async { MainActor.assumeIsolated { deliver(value) } }
        }
    }
}

/// The live reader: the login session dictionary, the main display and the screen saver engine.
public final class LiveSystemScreenReader: SystemScreenReading {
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
    /// The notification flags are hints; a read never touches the system and never notifies.
    /// While the flags say "asleep or locked", one cancellable re-check (`recheckInterval`) reads the
    /// real state, so a missed unlock or wake notification can never leave the screen stuck.
    public var isScreenAsleepOrLocked: Bool { flagsSayAsleepOrLocked }

    private var flagsSayAsleepOrLocked: Bool {
        screensAsleep || systemAsleep || locked || sessionInactive || screenSaverActive
    }

    static let recheckInterval: Duration = .seconds(5)
    /// After an unlock or wake notification that the system does not confirm yet, look again soon
    /// instead of waiting a full `recheckInterval`.
    static let followUpInterval: Duration = .milliseconds(300)

    /// Schedules a block after a delay and returns its cancel. Injectable so tests fire it by hand.
    public typealias Recheck = @MainActor (Duration, @escaping @MainActor () -> Void) -> @MainActor () -> Void

    public nonisolated static let liveRecheck: Recheck = { delay, block in
        let task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            block()
        }
        return { task.cancel() }
    }

    /// The screen saver's distributed notifications (it may run without locking the screen).
    public nonisolated static let screenSaverDidStart = "com.apple.screensaver.didstart"
    public nonisolated static let screenSaverDidStop = "com.apple.screensaver.didstop"

    private var screensAsleep = false
    private var systemAsleep = false
    private var locked = false
    private var sessionInactive = false
    private var screenSaverActive = false
    private let reader: any SystemScreenReading
    private let offMain: any OffMainRunning
    /// Bumped by every flag set from a notification (not by a read's own result), so a read that
    /// started before one is known to be stale.
    private var generation = 0
    private var readsInFlight = 0
    private let recheck: Recheck
    private var cancelRecheck: (@MainActor () -> Void)?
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
                recheck: @escaping Recheck = PowerState.liveRecheck,
                offMain: any OffMainRunning = LiveOffMainRunner(),
                appCenter: NotificationCenter = .default,
                workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
                distributedCenter: NotificationCenter = DistributedNotificationCenter.default()) {
        self.reader = reader
        self.recheck = recheck
        self.offMain = offMain
        self.appCenter = appCenter
        self.workspaceCenter = workspaceCenter
        self.distributedCenter = distributedCenter
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        thermalState = ProcessInfo.processInfo.thermalState
        isOnBuiltInDisplayOnly = Self.readBuiltInOnly()
        installObservers()
        // The power source and the screen state are read off the main thread; the defaults hold
        // for the moment before the answers arrive.
        refreshSource()
        reconcile()
        keepRecheckArmed()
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
        keepRecheckArmed()
        if before != (source, isLowPowerMode, flagsSayAsleepOrLocked, thermalState, isOnBuiltInDisplayOnly) { notify() }
    }

    /// One re-check is armed while the flags say asleep or locked, and none otherwise.
    private func keepRecheckArmed() {
        if flagsSayAsleepOrLocked {
            guard cancelRecheck == nil else { return }
            cancelRecheck = recheck(Self.recheckInterval) { [weak self] in
                guard let self else { return }
                self.cancelRecheck = nil
                self.reconcile()
            }
        } else {
            cancelRecheck?()
            cancelRecheck = nil
        }
    }

    /// The app became active: the user is here, so the system cannot be asleep. Ask it, but only
    /// when the flags say asleep or locked (a plain app switch reads nothing).
    private func activated() {
        guard flagsSayAsleepOrLocked else { return }
        generation += 1
        systemAsleep = false
        reconcile()
    }

    /// Re-derives the screen state from the system instead of trusting the flag history. The read
    /// runs off the main thread. Called on every "off" edge, on activation and on wake, and by the
    /// re-check. `followUp`: the call comes from an unlock or wake notification, so if the system
    /// still says asleep or locked, look again after `followUpInterval`, not `recheckInterval`.
    func reconcile(followUp: Bool = false) {
        let started = generation
        readsInFlight += 1
        let reader = self.reader
        offMain.run({ reader.read() }, deliver: { [weak self] truth in
            self?.reconciled(truth, startedAt: started, followUp: followUp)
        })
    }

    private func reconciled(_ truth: SystemScreenSnapshot, startedAt started: Int, followUp: Bool) {
        readsInFlight -= 1
        // A hint arrived while this read was out, so it may predate it: read again. (A newer read
        // already out will do that itself.)
        guard started == generation else {
            if readsInFlight == 0 { reconcile(followUp: followUp) }
            return
        }
        update { applyTruth(truth) }
        guard followUp, flagsSayAsleepOrLocked else { return }
        cancelRecheck?()
        cancelRecheck = recheck(Self.followUpInterval) { [weak self] in
            guard let self else { return }
            self.cancelRecheck = nil
            self.reconcile()
        }
    }

    private func applyTruth(_ truth: SystemScreenSnapshot) {
        locked = truth.screenLocked
        sessionInactive = !truth.onConsole
        screensAsleep = truth.displaysAsleep
        screenSaverActive = truth.screenSaverRunning
        // `systemAsleep` is not read from the system: only willSleep sets it and didWake clears it.
    }

    /// An "on" edge (locked, asleep, saver started): trust it as a hint until the next re-check.
    private func hint(_ change: () -> Void) {
        generation += 1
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

    /// Reads the power source off the main thread (IOPS) and applies it when it arrives.
    private func refreshSource() {
        offMain.run({ Self.readPowerSource() }, deliver: { [weak self] value in
            guard let self else { return }
            self.update { self.source = value }
        })
    }

    private func installObservers() {
        // Power source (IOKit).
        powerSourceNotification = PowerSourceNotification { [weak self] in self?.refreshSource() }

        // Low Power Mode.
        add(appCenter, Notification.Name.NSProcessInfoPowerStateDidChange) { me in
            me.update { me.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }

        // Thermal state and displays (v2).
        add(appCenter, ProcessInfo.thermalStateDidChangeNotification) { me in
            me.update { me.thermalState = ProcessInfo.processInfo.thermalState }
        }
        add(appCenter, NSApplication.didChangeScreenParametersNotification) { me in
            me.update { me.isOnBuiltInDisplayOnly = Self.readBuiltInOnly() }
        }
        // Activation: the user is here, so whatever the flags say, ask the system.
        add(appCenter, NSApplication.didBecomeActiveNotification) { me in me.activated() }

        // Screens, system sleep and fast user switching. Every "off" edge re-reads the real state.
        let ws = workspaceCenter
        add(ws, NSWorkspace.screensDidSleepNotification) { me in me.hint { me.screensAsleep = true } }
        add(ws, NSWorkspace.screensDidWakeNotification) { me in me.reconcile(followUp: true) }
        add(ws, NSWorkspace.willSleepNotification) { me in me.hint { me.systemAsleep = true } }
        add(ws, NSWorkspace.didWakeNotification) { me in
            me.generation += 1
            me.update { me.systemAsleep = false }
            me.refreshSource()
            me.reconcile(followUp: true)
        }
        add(ws, NSWorkspace.sessionDidResignActiveNotification) { me in me.hint { me.sessionInactive = true } }
        add(ws, NSWorkspace.sessionDidBecomeActiveNotification) { me in me.reconcile(followUp: true) }
        add(ws, NSWorkspace.didActivateApplicationNotification) { me in me.activated() }

        // Screen lock.
        let dnc = distributedCenter
        add(dnc, Notification.Name("com.apple.screenIsLocked")) { me in me.hint { me.locked = true } }
        add(dnc, Notification.Name("com.apple.screenIsUnlocked")) { me in me.reconcile(followUp: true) }

        // Screen saver: counts as asleep, so the Island orders out and live work stops as for a lock.
        add(dnc, Notification.Name(Self.screenSaverDidStart)) { me in me.screenSaverChanged(active: true) }
        add(dnc, Notification.Name(Self.screenSaverDidStop)) { me in me.screenSaverChanged(active: false) }
    }

    /// The screen saver started or stopped (what its notifications call; tests call it directly).
    func screenSaverChanged(active: Bool) {
        if active { hint { screenSaverActive = true } } else {
            // The saver's engine may still be quitting, so its own stop notification wins over the read.
            generation += 1
            let started = generation
            let reader = self.reader
            offMain.run({ reader.read() }, deliver: { [weak self] truth in
                guard let self else { return }
                // A newer notification came while the read was out: let a fresh read decide.
                guard started == self.generation else { self.reconcile(); return }
                self.update { self.applyTruth(truth); self.screenSaverActive = false }
            })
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
