import AppKit
import ApplicationServices
import CoreGraphics
import QalmCore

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

/// The frontmost app's last menu title, read through Accessibility.
struct IslandMenuEdge: Sendable, Equatable {
    /// Right edge of the last title (x is the same in AppKit and CoreGraphics coordinates).
    var maxX: CGFloat
    /// Top of the title in CoreGraphics coordinates, which tells the display.
    var cgY: CGFloat
}

/// Everything the Island reads from the system, behind one seam so tests use a fake.
@MainActor protocol IslandSystemProviding: AnyObject {
    var screens: [IslandScreen] { get }
    /// Height of the primary display (the one at the global origin), for CG ↔ AppKit conversion.
    var primaryScreenHeight: CGFloat { get }
    /// On-screen windows (`CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)`).
    func windowList() -> [IslandWindowInfo]
    var frontmostPID: Int32? { get }
    /// The user set the menu bar to hide automatically (`MenuBarPresence.userAutoHidesMenuBar`).
    var menuBarAutoHides: Bool { get }
    /// "Displays have separate Spaces" (`NSScreen.screensHaveSeparateSpaces`): off, only the
    /// primary display has a menu bar.
    var screensHaveSeparateSpaces: Bool { get }
    /// Reads `AXFullScreen` of the app's focused window off the main thread with a 150 ms
    /// timeout; nil without Accessibility or on failure.
    func readFocusedWindowFullScreen(pid: Int32, _ completion: @escaping @MainActor @Sendable (Bool?) -> Void)
    /// Reads the frontmost app's menu bar off the main thread with a 150 ms timeout; nil without
    /// Accessibility or on failure.
    func readMenuEdge(pid: Int32, _ completion: @escaping @MainActor @Sendable (IslandMenuEdge?) -> Void)
    /// qalm may read other apps' menus (Accessibility): without it the Island cannot see where
    /// an app's menus end, so a wing may cover a menu title.
    var accessibilityTrusted: Bool { get }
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

    var primaryScreenHeight: CGFloat {
        NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height ?? NSScreen.screens.first?.frame.height ?? 0
    }

    func windowList() -> [IslandWindowInfo] {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var bundles: [Int32: String?] = [:]
        return raw.compactMap { entry in
            guard let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { return nil }
            // Window numbers stay Int: some (our own status items) do not fit `CGWindowID`.
            let number = (entry[kCGWindowNumber as String] as? NSNumber)?.intValue ?? 0
            let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            var info = IslandWindowInfo(number: number, layer: layer, bounds: bounds, ownerPID: pid,
                                        ownerName: entry[kCGWindowOwnerName as String] as? String)
            if layer == MenuBarOccupancy.statusItemLayer {
                // What the item is (never-cover rules): its name when macOS gives it, its owner's bundle.
                info.name = entry[kCGWindowName as String] as? String
                if bundles[pid] == nil {
                    bundles[pid] = .some(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
                }
                info.ownerBundleID = bundles[pid] ?? nil
            }
            return info
        }
    }

    var frontmostPID: Int32? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    var menuBarAutoHides: Bool { MenuBarPresence.userAutoHidesMenuBar() }

    var screensHaveSeparateSpaces: Bool { NSScreen.screensHaveSeparateSpaces }

    func readFocusedWindowFullScreen(pid: Int32, _ completion: @escaping @MainActor @Sendable (Bool?) -> Void) {
        guard AXIsProcessTrusted() else {
            completion(nil)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let fullScreen = Self.focusedWindowFullScreen(pid: pid)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(fullScreen) }
            }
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

    var accessibilityTrusted: Bool { AXIsProcessTrusted() }

    func readMenuEdge(pid: Int32, _ completion: @escaping @MainActor @Sendable (IslandMenuEdge?) -> Void) {
        guard AXIsProcessTrusted() else {
            completion(nil)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let edge = Self.lastMenuTitle(pid: pid)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(edge) }
            }
        }
    }

    /// Runs off the main thread. Reads `kAXMenuBarAttribute`, then the frame of its last child.
    nonisolated static func lastMenuTitle(pid: Int32) -> IslandMenuEdge? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, IslandConstants.accessibilityTimeout)
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &barRef) == .success,
              let barRef, CFGetTypeID(barRef) == AXUIElementGetTypeID() else { return nil }
        let bar = barRef as! AXUIElement   // checked by type ID above
        AXUIElementSetMessagingTimeout(bar, IslandConstants.accessibilityTimeout)
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement], let last = children.last else { return nil }
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(last, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(last, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let positionRef, let sizeRef,
              CFGetTypeID(positionRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionRef as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { return nil }
        return IslandMenuEdge(maxX: position.x + size.width, cgY: position.y)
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
        // An open menu (any app's, a status item's) holds hover off, so the Island never opens
        // over a menu being used. Notifications only; no event monitor.
        let distributed = DistributedNotificationCenter.default()
        add(distributed, Notification.Name("com.apple.HIToolbox.beginMenuTrackingNotification"), .menuTracking(true))
        add(distributed, Notification.Name("com.apple.HIToolbox.endMenuTrackingNotification"), .menuTracking(false))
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
        observerCount += entries.count
        let count = entries.count
        nonisolated(unsafe) let installed = entries
        return ObservationToken { [weak self] in
            performOnMain {
                for (nc, token) in installed { nc.removeObserver(token) }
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
