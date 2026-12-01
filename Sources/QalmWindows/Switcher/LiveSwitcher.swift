import AppKit
import ApplicationServices

/// Brings one AX window forward.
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
}

/// Enumerates windows from `CGWindowListCopyWindowInfo` (z-order and process IDs only) and each
/// regular app's `kAXWindowsAttribute` (titles, minimized state, the element to act on).
@MainActor final class LiveWindowEnumerator: WindowEnumerating, LayoutWindowEnumerating {
    /// One switchable window with everything either consumer needs.
    private struct Collected {
        var record: AXWindowRecord
        var handle: AXSwitchableWindow
        var bundleID: String?
        /// Position among the app's switchable windows, in `kAXWindowsAttribute` order.
        var order: Int
        var isOnScreen: Bool
    }

    func enumerate() -> [(row: SwitcherRow, window: any SwitchableWindow)] {
        collect().enumerated().map { position, item in
            let record = item.record
            let row = SwitcherRow(id: position, pid: record.pid,
                                  title: record.title.isEmpty ? record.appName : record.title,
                                  appName: record.appName, isMinimized: record.isMinimized,
                                  isOnScreen: item.isOnScreen)
            return (row, item.handle)
        }
    }

    /// For window layouts: every switchable window with its app's bundle ID and its order within the app.
    func enumerateForLayout() -> [(info: LayoutWindowInfo, window: any SnappableWindow)] {
        collect().compactMap { item in
            guard let bundleID = item.bundleID else { return nil }
            let info = LayoutWindowInfo(bundleID: bundleID, order: item.order, frame: item.record.frame,
                                        isOnScreen: item.isOnScreen, isMinimized: item.record.isMinimized)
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
                                           bundleID: running.bundleIdentifier, order: order, isOnScreen: false))
                order += 1
            }
        }

        let (ranking, onScreenCount) = SwitcherOrdering.order(onScreen: Self.onScreenWindows(pids: regularPIDs),
                                           axWindows: records, appOrder: apps.map(\.processIdentifier))
        return ranking.enumerated().map { position, index in
            var item = collected[index]
            item.isOnScreen = position < onScreenCount
            return item
        }
    }

    /// Standard windows and dialogs; skips floating palettes, sheets and system dialogs.
    private static func isSwitchable(_ window: AXUIElement) -> Bool {
        guard AX.string(window, kAXRoleAttribute) == kAXWindowRole else { return false }
        let subrole = AX.string(window, kAXSubroleAttribute)
        return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole
    }

    private static func onScreenWindows(pids: Set<pid_t>) -> [OnScreenWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pids.contains(pid),
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { return nil }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0 { return nil }
            return OnScreenWindow(pid: pid, frame: bounds)
        }
    }

}

/// Current modifier state from `NSEvent.modifierFlags` (a public class property; no tap).
@MainActor final class LiveModifierState: ModifierStateProviding {
    var controlOrOptionHeld: Bool {
        !NSEvent.modifierFlags.intersection([.control, .option]).isEmpty
    }
}
