import AppKit
import ApplicationServices
import CoreGraphics
import QalmCore
import Synchronization

/// System events the Island reacts to. No global input monitor: only notifications.
enum IslandSystemEvent: Sendable, Equatable {
    /// `NSApplication.didChangeScreenParametersNotification`.
    case screensChanged
    /// `NSWorkspace.didActivateApplicationNotification`.
    case appActivated
    /// `NSWorkspace.activeSpaceDidChangeNotification`.
    case spaceChanged
    /// An app launched or quit (status items may have come or gone).
    case appsChanged
    /// One of qalm's own status item windows (the menu bar readout) moved or changed width.
    case statusItemsChanged
    /// A menu began (true) or ended (false) tracking in any app: the HIToolbox distributed
    /// notifications `com.apple.HIToolbox.begin/endMenuTrackingNotification`.
    case menuTracking(Bool)
    /// The shared window list (or the auto-hide setting) was read again off the main thread and differs.
    case windowsChanged
    /// The Accessibility grant may have changed (`com.apple.accessibility.api`): trust is read again.
    case accessibilityChanged
    /// The frontmost app's focused or main window changed (an `AXObserver`): its menus may differ.
    case frontWindowChanged
    /// An app quit (its PID): what was cached for it goes.
    case appTerminated(Int32)
}

/// The last frame seen per status bar window, so a notification with an unchanged frame is dropped.
@MainActor private final class StatusWindowFrames {
    private var frames: [Int: CGRect] = [:]

    func changed(_ window: NSWindow) -> Bool {
        let key = window.windowNumber
        guard frames[key] != window.frame else { return false }
        if frames.count >= 64 { frames.removeAll() }   // status windows come and go: stay bounded
        frames[key] = window.frame
        return true
    }
}

/// The frontmost app's menu titles, read through Accessibility: every title of its menu bar in
/// CoreGraphics global coordinates (top-left origin). macOS puts the titles that do not fit left
/// of a notch on its right, so the titles can sit on both sides of it.
struct IslandMenuTitles: Sendable, Equatable {
    var frames: [CGRect]
}

/// One menu read, which also tells whether qalm may use Accessibility (checked on the reading
/// queue, never on main).
enum IslandMenuRead: Sendable, Equatable {
    /// Accessibility is not granted.
    case untrusted
    /// Granted, but this read failed: the menus count as reaching the notch.
    case failed
    case titles(IslandMenuTitles)
}

/// Everything the Island reads from the system, behind one seam so tests use a fake.
@MainActor protocol IslandSystemProviding: AnyObject {
    var screens: [IslandScreen] { get }
    /// Height of the primary display (the one at the global origin), for CG ↔ AppKit conversion.
    var primaryScreenHeight: CGFloat { get }
    /// The last on-screen window list read (`IslandWindowListReader`): never a read on main.
    var windowList: [IslandWindowInfo] { get }
    /// A window list has landed at least once. Before that the status items are unknown, so
    /// nothing is measured from `windowList` and the closed Island stays the bare notch.
    var windowListLoaded: Bool { get }
    /// Reads the window list again off the main thread; `.windowsChanged` follows when it differs.
    func refreshWindowList()
    var frontmostPID: Int32? { get }
    /// The user set the menu bar to hide automatically (cached; read off main when it may have changed).
    var menuBarAutoHides: Bool { get }
    /// "Displays have separate Spaces" (`NSScreen.screensHaveSeparateSpaces`): off, only the
    /// primary display has a menu bar.
    var screensHaveSeparateSpaces: Bool { get }
    /// Reads `AXFullScreen` of the app's focused window off the main thread with a 150 ms
    /// timeout; nil without Accessibility or on failure.
    func readFocusedWindowFullScreen(pid: Int32, _ completion: @escaping @MainActor @Sendable (Bool?) -> Void)
    /// Reads the app's menu titles off the main thread with a 150 ms timeout per call. The answer
    /// also carries whether Accessibility is granted (`AXIsProcessTrusted`: a check, never a
    /// prompt, made on the reading queue). Without titles the Island treats the menus as
    /// reaching the notch.
    func readMenuTitles(pid: Int32, _ completion: @escaping @MainActor @Sendable (IslandMenuRead) -> Void)
    /// Watches this app's focused-window and main-window changes (`AXObserver`, set up off main);
    /// `.frontWindowChanged` follows. nil stops watching.
    func watchFrontApp(pid: Int32?)
    /// Opens macOS's own Accessibility flow (`AXIsProcessTrustedWithOptions` with the prompt
    /// option). Only after the person chose "Allow" in the Island's prompt or Settings.
    func requestAccessibility()
    /// Starts the notification observers; the token removes them.
    func observe(_ handler: @escaping @MainActor (IslandSystemEvent) -> Void) -> ObservationToken
    /// Notification observers installed now (Diagnostics).
    var observerCount: Int { get }
    func appName(bundleID: String) -> String
}

@MainActor final class LiveIslandSystem: IslandSystemProviding {
    private(set) var observerCount = 0
    /// How many live systems this process has made; the test harness asserts it never moves.
    private(set) static var created = 0
    private let reader = IslandWindowListReader.shared
    /// Accessibility reads, one at a time (each call has a timeout), never on main.
    private static let accessibility = IslandBackground.serial("qalm.island.accessibility")
    /// Each kind of read keeps only the newest request waiting behind the one in flight, so a
    /// hung front app delays the next read by one timeout, not by every read asked meanwhile.
    private static let fullScreenReads = IslandLatestReadLane<Bool?>(background: accessibility)
    private static let menuReads = IslandLatestReadLane<IslandMenuRead>(background: accessibility)

    init() { Self.created += 1 }

    var screens: [IslandScreen] {
        let main = NSScreen.main
        return NSScreen.screens.map { screen in
            let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            return IslandScreen(id: number, frame: screen.frame, visibleFrame: screen.visibleFrame,
                                notch: ScreenGeometry.notch(of: screen), isBuiltIn: CGDisplayIsBuiltin(number) != 0,
                                isMain: screen == main, scale: screen.backingScaleFactor)
        }
    }

    var primaryScreenHeight: CGFloat { Self.primaryScreenHeight() }

    static func primaryScreenHeight() -> CGFloat {
        NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height ?? NSScreen.screens.first?.frame.height ?? 0
    }

    var windowList: [IslandWindowInfo] { reader.windows }

    var windowListLoaded: Bool { reader.hasRead }

    func refreshWindowList() { reader.refresh() }

    var frontmostPID: Int32? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    var menuBarAutoHides: Bool { reader.autoHidesMenuBar }

    var screensHaveSeparateSpaces: Bool { NSScreen.screensHaveSeparateSpaces }

    func readFocusedWindowFullScreen(pid: Int32, _ completion: @escaping @MainActor @Sendable (Bool?) -> Void) {
        // A superseded read is answered "unknown": the controller has already moved to a newer
        // read generation, so it drops this answer.
        Self.fullScreenReads.submit({ AXIsProcessTrusted() ? LiveIslandSystem.focusedWindowFullScreen(pid: pid) : nil }) { outcome in
            if case .value(let fullScreen) = outcome { completion(fullScreen) } else { completion(nil) }
        }
    }

    /// Runs off the main thread. Reads the focused window, then its `AXFullScreen`.
    nonisolated static func focusedWindowFullScreen(pid: Int32) -> Bool? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, IslandConstants.accessibilityTimeout)
        var windowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &windowRef) == .success,
              let windowRef, CFGetTypeID(windowRef) == AXUIElementGetTypeID() else { return nil }
        let window = windowRef as! AXUIElement   // checked by type ID above
        AXUIElementSetMessagingTimeout(window, IslandConstants.accessibilityTimeout)
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &valueRef) == .success,
              let number = valueRef as? NSNumber else { return nil }
        return number.boolValue
    }

    func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func readMenuTitles(pid: Int32, _ completion: @escaping @MainActor @Sendable (IslandMenuRead) -> Void) {
        // `AXIsProcessTrusted` only checks: it never prompts. Off main, like the read itself.
        // A superseded read is answered `.failed`; the controller drops it (a newer read is coming).
        Self.menuReads.submit({
            guard AXIsProcessTrusted() else { return .untrusted }
            return LiveIslandSystem.menuTitles(pid: pid).map(IslandMenuRead.titles) ?? .failed
        }) { outcome in
            if case .value(let read) = outcome { completion(read) } else { completion(.failed) }
        }
    }

    /// The window-change observer of the frontmost app: created and torn down on the accessibility
    /// queue (adding a notification is an IPC to the app), its run loop source on the main run
    /// loop, where the callback only hops to `.frontWindowChanged`.
    private var watch: AppWindowWatch?
    private var sink: (@MainActor (IslandSystemEvent) -> Void)?

    func watchFrontApp(pid: Int32?) {
        let old = watch
        watch = nil
        if let old { Self.accessibility.perform { old.stop() } }
        guard let pid else { return }
        let new = AppWindowWatch { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.sink?(.frontWindowChanged) } }
        }
        watch = new
        Self.accessibility.perform {
            guard AXIsProcessTrusted() else { return }
            new.start(pid: pid)
        }
    }

    /// Runs off the main thread. Reads `kAXMenuBarAttribute`, then each title's position and size
    /// (one call per title). Any failure is nil: a menu the read missed must not count as absent.
    nonisolated static func menuTitles(pid: Int32) -> IslandMenuTitles? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, IslandConstants.accessibilityTimeout)
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &barRef) == .success,
              let barRef, CFGetTypeID(barRef) == AXUIElementGetTypeID() else { return nil }
        let bar = barRef as! AXUIElement   // checked by type ID above
        AXUIElementSetMessagingTimeout(bar, IslandConstants.accessibilityTimeout)
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return nil }   // an empty list is a real answer
        let attributes = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        var frames: [CGRect] = []
        for child in children {
            AXUIElementSetMessagingTimeout(child, IslandConstants.accessibilityTimeout)
            var valuesRef: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(child, attributes, AXCopyMultipleAttributeOptions(rawValue: 0),
                                                         &valuesRef) == .success,
                  let values = valuesRef as? [AnyObject], values.count == 2,
                  CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID() else { return nil }
            var position = CGPoint.zero
            var size = CGSize.zero
            guard AXValueGetValue(values[0] as! AXValue, .cgPoint, &position),
                  AXValueGetValue(values[1] as! AXValue, .cgSize, &size) else { return nil }
            if size.width > 0 { frames.append(CGRect(origin: position, size: size)) }
        }
        return IslandMenuTitles(frames: frames)
    }

    func observe(_ handler: @escaping @MainActor (IslandSystemEvent) -> Void) -> ObservationToken {
        let workspace = NSWorkspace.shared.notificationCenter
        let center = NotificationCenter.default
        var entries: [(NotificationCenter, any NSObjectProtocol)] = []
        func add(_ nc: NotificationCenter, _ name: Notification.Name, _ event: IslandSystemEvent) {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler(event) }
            }
            entries.append((nc, token))
        }
        add(center, NSApplication.didChangeScreenParametersNotification, .screensChanged)
        add(workspace, NSWorkspace.didActivateApplicationNotification, .appActivated)
        add(workspace, NSWorkspace.activeSpaceDidChangeNotification, .spaceChanged)
        add(workspace, NSWorkspace.didLaunchApplicationNotification, .appsChanged)
        add(workspace, NSWorkspace.didTerminateApplicationNotification, .appsChanged)
        let quit = workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { handler(.appTerminated(pid)) }
        }
        entries.append((workspace, quit))
        // An open menu (any app's, a status item's) holds hover off, so the Island never opens
        // over a menu being used. Notifications only; no event monitor.
        let distributed = DistributedNotificationCenter.default()
        add(distributed, Notification.Name("com.apple.HIToolbox.beginMenuTrackingNotification"), .menuTracking(true))
        add(distributed, Notification.Name("com.apple.HIToolbox.endMenuTrackingNotification"), .menuTracking(false))
        // A grant or revoke in System Settings, seen at once (no relaunch).
        add(distributed, Notification.Name("com.apple.accessibility.api"), .accessibilityChanged)
        // The readout widening or narrowing moves every status item left of it: re-measure, only
        // when a status bar window's frame really changed (the controller coalesces bursts).
        let frames = StatusWindowFrames()
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { note in
                guard let window = note.object as? NSWindow,
                      NSStringFromClass(type(of: window)).contains("StatusBarWindow") else { return }
                MainActor.assumeIsolated {
                    guard frames.changed(window) else { return }
                    handler(.statusItemsChanged)
                }
            }
            entries.append((center, token))
        }
        // A fresh read of the shared window list (or the auto-hide setting) that differs.
        let windows = reader.observe { handler(.windowsChanged) }
        sink = handler
        let count = entries.count + 1
        observerCount += count
        nonisolated(unsafe) let installed = entries
        return ObservationToken { [weak self] in
            performOnMain {
                for (nc, token) in installed { nc.removeObserver(token) }
                windows.cancel()
                self?.sink = nil
                self?.watch.map { old in Self.accessibility.perform { old.stop() } }
                self?.watch = nil
                self?.observerCount -= count
            }
        }
    }

    func appName(bundleID: String) -> String {
        if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }),
           let name = app.localizedName {
            return name
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }
}

/// What the AX observer's callback gets as its refcon: retained by the watch for as long as the
/// observer's run loop source can fire, so a callback can never touch freed memory. `stop()` sets
/// the flag first, so a callback already on its way does nothing.
nonisolated final class AppWindowWatchRefcon: @unchecked Sendable {
    private let onChange: @Sendable () -> Void
    private let stopped = Mutex(false)

    init(onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }

    var isStopped: Bool { stopped.withLock { $0 } }
    func stop() { stopped.withLock { $0 = true } }

    /// The callback body: runs `onChange` unless stopped.
    func fire() {
        guard !isStopped else { return }
        onChange()
    }

    /// The callback's entry from the C refcon (borrowed: the watch holds the retain).
    static func fire(refcon: UnsafeMutableRawPointer?) {
        guard let refcon else { return }
        Unmanaged<AppWindowWatchRefcon>.fromOpaque(refcon).takeUnretainedValue().fire()
    }

    /// Ends a retained refcon: `removeSource` (the run loop source's removal) and then the release,
    /// both through `onMain`, in that order. The source fires only on the main run loop, so once it
    /// is removed there, no callback is running or can start, and only then is the box freed.
    static func teardown(_ refcon: UnsafeMutableRawPointer, removeSource: @escaping @Sendable () -> Void,
                         onMain: (@escaping @Sendable () -> Void) -> Void) {
        nonisolated(unsafe) let refcon = refcon
        onMain {
            removeSource()
            Unmanaged<AppWindowWatchRefcon>.fromOpaque(refcon).release()
        }
    }
}

/// One `AXObserver` for the focused-window and main-window notifications of one app. Touched
/// only on the accessibility queue (start, stop), apart from the callback (on the main run loop),
/// which only calls `onChange` through the retained, stoppable refcon.
nonisolated private final class AppWindowWatch: @unchecked Sendable {
    let onChange: @Sendable () -> Void
    private var observer: AXObserver?
    private var refcon: UnsafeMutableRawPointer?
    private var stopped = false

    init(onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }

    func start(pid: pid_t) {
        guard !stopped else { return }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in AppWindowWatchRefcon.fire(refcon: refcon) }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, IslandConstants.accessibilityTimeout)
        let box = Unmanaged.passRetained(AppWindowWatchRefcon(onChange: onChange)).toOpaque()
        for name in [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification] {
            _ = AXObserverAddNotification(created, app, name as CFString, box)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
        refcon = box
    }

    func stop() {
        stopped = true
        guard let refcon, let observer else { return }
        self.refcon = nil
        self.observer = nil
        Unmanaged<AppWindowWatchRefcon>.fromOpaque(refcon).takeUnretainedValue().stop()
        nonisolated(unsafe) let source = AXObserverGetRunLoopSource(observer)
        nonisolated(unsafe) let kept = observer
        AppWindowWatchRefcon.teardown(refcon, removeSource: {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            _ = kept                       // the observer lives until its source is gone
        }, onMain: { DispatchQueue.main.async(execute: $0) })
    }
}
