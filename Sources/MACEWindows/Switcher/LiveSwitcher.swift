import AppKit
import ApplicationServices

/// Brings one AX window forward.
@MainActor final class AXSwitchableWindow: SwitchableWindow {
    let element: AXUIElement
    let pid: pid_t
    private let app: AXUIElement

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
@MainActor final class LiveWindowEnumerator: WindowEnumerating {
    func enumerate() -> [(row: SwitcherRow, window: any SwitchableWindow)] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ownPID && !$0.isTerminated
        }
        let regularPIDs = Set(apps.map(\.processIdentifier))

        var records: [AXWindowRecord] = []
        var handles: [AXSwitchableWindow] = []
        for running in apps {
            let pid = running.processIdentifier
            let app = AX.application(pid, timeout: 0.25)
            let name = running.localizedName ?? "App"
            for window in AX.elements(app, kAXWindowsAttribute) where Self.isSwitchable(window) {
                let title = AX.string(window, kAXTitleAttribute) ?? ""
                records.append(AXWindowRecord(pid: pid, appName: name, title: title, frame: AX.frame(window),
                                              isMinimized: AX.bool(window, kAXMinimizedAttribute) ?? false))
                handles.append(AXSwitchableWindow(element: window, pid: pid, app: app))
            }
        }

        let (order, onScreenCount) = SwitcherOrdering.order(onScreen: Self.onScreenWindows(pids: regularPIDs),
                                           axWindows: records, appOrder: apps.map(\.processIdentifier))
        return order.enumerated().map { position, index in
            let record = records[index]
            let row = SwitcherRow(id: position, pid: record.pid,
                                  title: record.title.isEmpty ? record.appName : record.title,
                                  appName: record.appName, isMinimized: record.isMinimized,
                                  isOnScreen: position < onScreenCount)
            return (row, handles[index])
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
