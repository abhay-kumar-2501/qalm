import AppKit
import AvionicsCore

enum SystemAction: String, CaseIterable, Sendable {
    case lock, sleep, toggleDarkMode, emptyTrash

    var title: String {
        switch self {
        case .lock: return "Lock Screen"
        case .sleep: return "Sleep"
        case .toggleDarkMode: return "Toggle Dark Mode"
        case .emptyTrash: return "Empty Trash"
        }
    }

    var subtitle: String {
        switch self {
        case .lock: return "Same as ⌃⌘Q (needs Accessibility)"
        case .sleep: return "Put this Mac to sleep"
        case .toggleDarkMode: return "Switch between light and dark appearance"
        case .emptyTrash: return "Permanently delete everything in the Trash (asks first)"
        }
    }

    var symbol: String {
        switch self {
        case .lock: return "lock"
        case .sleep: return "moon.zzz"
        case .toggleDarkMode: return "circle.lefthalf.filled"
        case .emptyTrash: return "trash"
        }
    }

    var keywords: [String] {
        switch self {
        case .lock: return ["lock", "lock screen"]
        case .sleep: return ["sleep", "sleep now"]
        case .toggleDarkMode: return ["dark mode", "light mode", "appearance", "toggle dark"]
        case .emptyTrash: return ["empty trash", "trash", "bin"]
        }
    }

    /// Best fuzzy score over the title and keywords, mapped to 0.5 ... 0.9.
    func score(for query: String) -> Double? {
        ([title] + keywords).compactMap { Ranking.commandScore(query: query, title: $0) }.max()
    }
}

enum ScriptOutcome: Equatable, Sendable {
    case ok(String)
    case notPermitted
    case failed(String)
}

@MainActor protocol ScriptRunning: AnyObject {
    func run(_ source: String) -> ScriptOutcome
}

@MainActor protocol ProcessLaunching: AnyObject {
    func launch(_ path: String, arguments: [String]) throws
}

/// Tells the user something went wrong, with a shortcut to the right System Settings pane.
@MainActor protocol UserNotifying: AnyObject {
    func report(title: String, message: String, settingsFor permission: Permission?)
}

/// System actions (section 5.1). They run only when the user picks them, and do what the
/// equivalent macOS control does. Destructive ones go through `ConfirmationPresenting`.
@MainActor final class SystemActions {
    private let permissions: any PermissionChecking
    private let confirmer: any ConfirmationPresenting
    private let keystrokes: any KeystrokePosting
    private let scripts: any ScriptRunning
    private let processes: any ProcessLaunching
    private let notifier: any UserNotifying
    private let settleDelay: Duration

    init(permissions: any PermissionChecking, confirm: any ConfirmationPresenting,
         keystrokes: any KeystrokePosting,
         scripts: any ScriptRunning = AppleScriptRunner(),
         processes: any ProcessLaunching = ProcessLauncher(),
         notifier: (any UserNotifying)? = nil,
         settleDelay: Duration = .milliseconds(200)) {
        self.permissions = permissions
        self.confirmer = confirm
        self.keystrokes = keystrokes
        self.scripts = scripts
        self.processes = processes
        self.notifier = notifier ?? AlertNotifier(permissions: permissions)
        self.settleDelay = settleDelay
    }

    func run(_ action: SystemAction, host: any CommandBarHosting) async {
        // Hide first so keystrokes and dialogs reach the user's app, not the command bar.
        host.hide()
        switch action {
        case .lock: await lock()
        case .sleep: sleep()
        case .toggleDarkMode: toggleDarkMode()
        case .emptyTrash: await emptyTrash()
        }
    }

    private func lock() async {
        try? await Task.sleep(for: settleDelay)   // let the previous app regain key focus
        do {
            try keystrokes.post(.lockScreen)
        } catch KeystrokeError.accessibilityNotGranted {
            notifier.report(title: "Lock Screen needs Accessibility",
                            message: "Avionics locks the screen by sending ⌃⌘Q, which macOS only allows with Accessibility access.",
                            settingsFor: .accessibility)
        } catch {
            notifier.report(title: "Could not lock the screen", message: "The key event could not be created.", settingsFor: nil)
        }
    }

    private func sleep() {
        do {
            try processes.launch("/usr/bin/pmset", arguments: ["sleepnow"])
        } catch {
            notifier.report(title: "Could not sleep", message: "pmset sleepnow failed to start: \(error.localizedDescription)", settingsFor: nil)
        }
    }

    static let darkModeScript = """
        tell application "System Events" to tell appearance preferences to set dark mode to not dark mode
        """
    static let trashCountScript = #"tell application "Finder" to count items of trash"#
    static let emptyTrashScript = #"tell application "Finder" to empty trash"#

    private func toggleDarkMode() {
        if permissions.status(.automationSystemEvents) == .denied { return reportDenied(.automationSystemEvents, "System Events", "toggle dark mode") }
        switch scripts.run(Self.darkModeScript) {
        case .ok: break
        case .notPermitted: reportDenied(.automationSystemEvents, "System Events", "toggle dark mode")
        case .failed(let message): notifier.report(title: "Could not toggle dark mode", message: message, settingsFor: nil)
        }
    }

    private func emptyTrash() async {
        if permissions.status(.automationFinder) == .denied { return reportDenied(.automationFinder, "Finder", "empty the Trash") }
        let count: Int
        switch scripts.run(Self.trashCountScript) {
        case .ok(let text): count = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        case .notPermitted: return reportDenied(.automationFinder, "Finder", "empty the Trash")
        case .failed(let message): return notifier.report(title: "Could not read the Trash", message: message, settingsFor: nil)
        }
        guard count > 0 else {
            notifier.report(title: "The Trash is empty", message: "There is nothing to delete.", settingsFor: nil)
            return
        }
        let request = ConfirmationRequest(
            title: "Empty the Trash?",
            message: "\(count) \(count == 1 ? "item" : "items") will be permanently deleted. This cannot be undone.",
            confirmTitle: "Empty Trash",
            style: .destructive)
        guard await confirmer.confirm(request) else { return }
        switch scripts.run(Self.emptyTrashScript) {
        case .ok: break
        case .notPermitted: reportDenied(.automationFinder, "Finder", "empty the Trash")
        case .failed(let message): notifier.report(title: "Could not empty the Trash", message: message, settingsFor: nil)
        }
    }

    private func reportDenied(_ permission: Permission, _ app: String, _ task: String) {
        notifier.report(title: "Avionics needs Automation access to \(app)",
                        message: "Allow Avionics to control \(app) in System Settings > Privacy & Security > Automation, then try again to \(task).",
                        settingsFor: permission)
    }
}

// MARK: Live implementations

@MainActor final class AppleScriptRunner: ScriptRunning {
    init() {}

    func run(_ source: String) -> ScriptOutcome {
        guard let script = NSAppleScript(source: source) else { return .failed("The script could not be created.") }
        var error: NSDictionary?
        let descriptor = script.executeAndReturnError(&error)
        if let error {
            let number = (error[NSAppleScript.errorNumber] as? Int) ?? 0
            if number == -1743 { return .notPermitted }
            return .failed((error[NSAppleScript.errorMessage] as? String) ?? "Apple event failed (\(number)).")
        }
        return .ok(descriptor.stringValue ?? "")
    }
}

@MainActor final class ProcessLauncher: ProcessLaunching {
    init() {}

    func launch(_ path: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try process.run()
    }
}

@MainActor final class AlertNotifier: UserNotifying {
    private let permissions: any PermissionChecking

    init(permissions: any PermissionChecking) { self.permissions = permissions }

    func report(title: String, message: String, settingsFor permission: Permission?) {
        let previous = NSWorkspace.shared.frontmostApplication
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        if permission != nil { alert.addButton(withTitle: "Open System Settings") }
        NSApp.activate()
        let response = alert.runModal()
        if let permission, response == .alertSecondButtonReturn {
            permissions.openSystemSettings(for: permission)
        } else if let previous, previous != NSRunningApplication.current {
            previous.activate()
        }
    }
}
