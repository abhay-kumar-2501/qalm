import AppKit
import ApplicationServices

/// Brings one AX window forward, and closes, minimises or hides it on the user's key press.
@MainActor final class AXSwitchableWindow: SwitchableWindow {
    let element: AXUIElement
    let pid: pid_t
    let app: AXUIElement

    init(element: AXUIElement, pid: pid_t, app: AXUIElement) {
        self.element = element
        self.pid = pid
        self.app = app
    }

    func focus() {
        if AX.bool(element, kAXMinimizedAttribute) == true {
            AX.set(element, kAXMinimizedAttribute, kCFBooleanFalse)
        }
        AX.set(element, kAXMainAttribute, kCFBooleanTrue)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        let running = NSRunningApplication(processIdentifier: pid)
        let activated = running?.activate() ?? false
        if !activated {
            // Cooperative activation may decline a request from an inactive app; the AX
            // frontmost attribute is the public fallback.
            AX.set(app, kAXFrontmostAttribute, kCFBooleanTrue)
        }
    }

    func close() -> Bool { AX.pressCloseButton(of: element) }

    func setMinimized(_ minimized: Bool) -> Bool { AX.setMinimized(element, minimized) }

    func hideApp() -> Bool { NSRunningApplication(processIdentifier: pid)?.hide() ?? false }
}

/// Enumerates windows from `CGWindowListCopyWindowInfo` (z-order, process IDs and window numbers
/// only) and each regular app's `kAXWindowsAttribute` (titles, minimized state, the element to act on).
@MainActor final class LiveWindowEnumerator: WindowEnumerating, LayoutWindowEnumerating {
    /// One switchable window with everything either consumer needs.
    private struct Collected {
        var record: AXWindowRecord
        var handle: AXSwitchableWindow
        var bundleID: String?
        var bundlePath: String?
        /// Position among the app's switchable windows, in `kAXWindowsAttribute` order.
        var order: Int
        var isOnScreen: Bool
        var windowNumber: UInt32?
        var isAppHidden = false
    }

    func enumerate() -> [(row: SwitcherRow, window: any SwitchableWindow)] {
        let screens = LiveScreenProvider().screens
        return collect().enumerated().map { position, item in
            let record = item.record
            let row = SwitcherRow(id: position, pid: record.pid,
                                  title: record.title.isEmpty ? record.appName : record.title,
                                  appName: record.appName, isMinimized: record.isMinimized,
                                  isOnScreen: item.isOnScreen, frame: record.frame,
                                  screenIndex: record.frame.flatMap { MiniScreenBuilder.screenIndex(for: $0, screens: screens) },
                                  windowNumber: item.windowNumber, bundlePath: item.bundlePath,
                                  isAppHidden: item.isAppHidden)
            return (row, item.handle)
        }
    }

    /// For window layouts: every switchable window with its app's bundle ID and its order within the app.
    func enumerateForLayout() -> [(info: LayoutWindowInfo, window: any SnappableWindow)] {
        collect().compactMap { item in
            guard let bundleID = item.bundleID else { return nil }
            let info = LayoutWindowInfo(bundleID: bundleID, order: item.order, frame: item.record.frame,
                                        isOnScreen: item.isOnScreen, isMinimized: item.record.isMinimized,
                                        title: item.record.title, windowNumber: item.windowNumber.map(Int.init))
            let window = AXWindow(element: item.handle.element, pid: item.handle.pid, app: item.handle.app)
            return (info, window)
        }
    }

    /// Windows in switcher order.
    private func collect() -> [Collected] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ownPID && !$0.isTerminated
        }
        let regularPIDs = Set(apps.map(\.processIdentifier))

        var records: [AXWindowRecord] = []
        var collected: [Collected] = []
        for running in apps {
            let pid = running.processIdentifier
            let app = AX.application(pid, timeout: 0.25)
            let name = running.localizedName ?? "App"
            var order = 0
            for window in AX.elements(app, kAXWindowsAttribute) where Self.isSwitchable(window) {
                let title = AX.string(window, kAXTitleAttribute) ?? ""
                let record = AXWindowRecord(pid: pid, appName: name, title: title, frame: AX.frame(window),
                                            isMinimized: AX.bool(window, kAXMinimizedAttribute) ?? false)
                records.append(record)
                collected.append(Collected(record: record,
                                           handle: AXSwitchableWindow(element: window, pid: pid, app: app),
                                           bundleID: running.bundleIdentifier, bundlePath: running.bundleURL?.path,
                                           order: order, isOnScreen: false, isAppHidden: running.isHidden))
                order += 1
            }
        }

        let onScreen = CGWindowList.onScreen(pids: regularPIDs).map {
            OnScreenWindow(pid: $0.pid, frame: $0.frame, windowNumber: $0.windowNumber)
        }
        let ranking = SwitcherOrdering.orderMatching(onScreen: onScreen, axWindows: records,
                                                     appOrder: apps.map(\.processIdentifier))
        return ranking.indices.enumerated().map { position, index in
            var item = collected[index]
            item.isOnScreen = position < ranking.onScreenCount
            item.windowNumber = ranking.matches[index].flatMap { onScreen[$0].windowNumber }
            return item
        }
    }

    /// Standard windows and dialogs; skips floating palettes, sheets and system dialogs.
    private static func isSwitchable(_ window: AXUIElement) -> Bool {
        guard AX.string(window, kAXRoleAttribute) == kAXWindowRole else { return false }
        let subrole = AX.string(window, kAXSubroleAttribute)
        return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole
    }
}

/// Current modifier state from `NSEvent.modifierFlags` (a public class property; no tap).
@MainActor final class LiveModifierState: ModifierStateProviding {
    var controlOrOptionHeld: Bool {
        !NSEvent.modifierFlags.intersection([.control, .option]).isEmpty
    }
}
