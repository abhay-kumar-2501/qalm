import AppKit
import QalmCore

/// The four system commands of MVP spec 5.1, moved here from the launcher (V2 spec 0B branch 2).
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

    /// Verb ID (`control.lock` ...).
    var verbID: String { "control.\(rawValue)" }

    /// Empty Trash cannot be undone; the others do what a macOS control does.
    var effect: VerbEffect { self == .emptyTrash ? .destructive : .benign }

    /// Best fuzzy score over the title and keywords, mapped to 0.5 ... 0.9.
    func score(for query: String) -> Double? {
        ControlRanking.bestScore(query: query, candidates: [title] + keywords)
    }
}

enum ScriptOutcome: Equatable, Sendable {
    case ok(String)
    case notPermitted
    case failed(String)
}

@MainActor protocol ScriptRunning: AnyObject {
    /// Runs off the main thread: an Apple event can block for seconds (a dialog, a slow app).
    func run(_ source: String) async -> ScriptOutcome
}

@MainActor protocol ProcessLaunching: AnyObject {
    func launch(_ path: String, arguments: [String]) throws
}

/// Tells the user something went wrong, with a shortcut to the right System Settings pane.
@MainActor protocol UserNotifying: AnyObject {
    func report(title: String, message: String, settingsFor permission: Permission?)
}

/// What one system action came to.
enum SystemResult: Equatable, Sendable {
    case done
    /// The user said no at the confirmation.
    case cancelled
    /// Nothing to do, said to the user (an empty Trash).
    case info(title: String, message: String)
    case failed(title: String, message: String, permission: Permission?)
}

/// System actions (MVP spec 5.1). They run only when the user picks them (or through their
/// verbs), and do what the equivalent macOS control does. From the command bar, Empty Trash goes
/// through `ConfirmationPresenting`; as a verb it does not, because a verb never asks for
/// confirmation itself (spec 3.7): its caller decides from the `.destructive` effect.
@MainActor final class SystemActions {
    private let permissions: any PermissionChecking
    private let confirmer: any ConfirmationPresenting
    private let keystrokes: any KeystrokePosting
    private let scripts: any ScriptRunning
    private let processes: any ProcessLaunching
    private let notifier: any UserNotifying
    private let inform: @MainActor (_ title: String, _ message: String) -> Void
    private let settleDelay: Duration

    /// The id of the notice an `.info` result is shown with.
    static let infoNoticeID = "control.system.info"

    /// `inform` shows information that needs no answer (a notice, which never takes focus);
    /// without it, information goes to `notifier` like a problem does.
    init(permissions: any PermissionChecking, confirm: any ConfirmationPresenting,
         keystrokes: any KeystrokePosting,
         scripts: any ScriptRunning = AppleScriptRunner(),
         processes: any ProcessLaunching = ProcessLauncher(),
         notifier: (any UserNotifying)? = nil,
         inform: (@MainActor (_ title: String, _ message: String) -> Void)? = nil,
         settleDelay: Duration = .milliseconds(200)) {
        self.permissions = permissions
        self.confirmer = confirm
        self.keystrokes = keystrokes
        self.scripts = scripts
        self.processes = processes
        let notifier = notifier ?? AlertNotifier(permissions: permissions)
        self.notifier = notifier
        self.inform = inform ?? { title, message in notifier.report(title: title, message: message, settingsFor: nil) }
        self.settleDelay = settleDelay
    }

    /// Command-bar path: hides the bar, asks before emptying the Trash, reports problems.
    func run(_ action: SystemAction, host: any CommandBarHosting) async {
        // Hide first so keystrokes and dialogs reach the user's app, not the command bar.
        host.hide()
        switch await perform(action, confirmDestructive: true) {
        case .done, .cancelled: break
        case .info(let title, let message): inform(title, message)
        case .failed(let title, let message, let permission): notifier.report(title: title, message: message, settingsFor: permission)
        }
    }

    /// Verb path: no confirmation and no alert; the outcome carries any problem.
    func runAsVerb(_ action: SystemAction) async -> VerbOutcome {
        switch await perform(action, confirmDestructive: false) {
        case .done: return .done(nil)
        case .cancelled: return .declined
        case .info(_, let message): return .done(message)
        case .failed(let title, let message, _): return .failed("\(title): \(message)")
        }
    }

    func perform(_ action: SystemAction, confirmDestructive: Bool) async -> SystemResult {
        switch action {
        case .lock: return await lock()
        case .sleep: return sleep()
        case .toggleDarkMode: return await toggleDarkMode()
        case .emptyTrash: return await emptyTrash(confirm: confirmDestructive)
        }
    }

    private func lock() async -> SystemResult {
        try? await Task.sleep(for: settleDelay)   // let the previous app regain key focus
        do {
            try keystrokes.post(.lockScreen)
            return .done
        } catch KeystrokeError.accessibilityNotGranted {
            return .failed(title: "Lock Screen needs Accessibility",
                           message: "qalm locks the screen by sending ⌃⌘Q, which macOS only allows with Accessibility access.",
                           permission: .accessibility)
        } catch {
            return .failed(title: "Could not lock the screen", message: "The key event could not be created.", permission: nil)
        }
    }

    private func sleep() -> SystemResult {
        do {
            try processes.launch("/usr/bin/pmset", arguments: ["sleepnow"])
            return .done
        } catch {
            return .failed(title: "Could not sleep",
                           message: "pmset sleepnow failed to start: \(error.localizedDescription)", permission: nil)
        }
    }

    static let darkModeScript = """
        tell application "System Events" to tell appearance preferences to set dark mode to not dark mode
        """
    static let trashCountScript = #"tell application "Finder" to count items of trash"#
    static let emptyTrashScript = #"tell application "Finder" to empty trash"#

    private func toggleDarkMode() async -> SystemResult {
        if permissions.status(.automationSystemEvents) == .denied { return denied(.automationSystemEvents, "System Events", "toggle dark mode") }
        switch await scripts.run(Self.darkModeScript) {
        case .ok: return .done
        case .notPermitted: return denied(.automationSystemEvents, "System Events", "toggle dark mode")
        case .failed(let message): return .failed(title: "Could not toggle dark mode", message: message, permission: nil)
        }
    }

    private func emptyTrash(confirm: Bool) async -> SystemResult {
        if permissions.status(.automationFinder) == .denied { return denied(.automationFinder, "Finder", "empty the Trash") }
        let count: Int
        switch await scripts.run(Self.trashCountScript) {
        case .ok(let text): count = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        case .notPermitted: return denied(.automationFinder, "Finder", "empty the Trash")
        case .failed(let message): return .failed(title: "Could not read the Trash", message: message, permission: nil)
        }
        guard count > 0 else {
            return .info(title: "The Trash is empty", message: "There is nothing to delete.")
        }
        if confirm {
            let request = ConfirmationRequest(
                title: "Empty the Trash?",
                message: "\(count) \(count == 1 ? "item" : "items") will be permanently deleted. This cannot be undone.",
                confirmTitle: "Empty Trash",
                style: .destructive)
            guard await confirmer.confirm(request) else { return .cancelled }
        }
        switch await scripts.run(Self.emptyTrashScript) {
        case .ok: return .done
        case .notPermitted: return denied(.automationFinder, "Finder", "empty the Trash")
        case .failed(let message): return .failed(title: "Could not empty the Trash", message: message, permission: nil)
        }
    }

    private func denied(_ permission: Permission, _ app: String, _ task: String) -> SystemResult {
        .failed(title: "qalm needs Automation access to \(app)",
                message: "Allow qalm to control \(app) in System Settings > Privacy & Security > Automation, then try again to \(task).",
                permission: permission)
    }
}

// MARK: Live implementations

@MainActor final class AppleScriptRunner: ScriptRunning {
    init() {}

    /// Scripts run in `/usr/bin/osascript` as a child process and are awaited without blocking:
    /// `NSAppleScript` is not thread-safe off the main thread (Apple), and on the main thread an
    /// Automation consent dialog or a slow Finder froze the whole app. As qalm's child, the
    /// process is attributed to qalm for Automation consent (the responsible process).
    func run(_ source: String) async -> ScriptOutcome {
        await withCheckedContinuation { continuation in
            Self.launch(source) { continuation.resume(returning: $0) }
        }
    }

    nonisolated private static func launch(_ source: String, completion: @escaping @Sendable (ScriptOutcome) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.terminationHandler = { finished in
            let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            completion(outcome(status: finished.terminationStatus, stdout: stdout, stderr: stderr))
        }
        do {
            try process.run()
        } catch {
            completion(.failed("The script could not be started."))
        }
    }

    /// Maps osascript's result: -1743 is "not allowed to send Apple events" (Automation denied).
    nonisolated static func outcome(status: Int32, stdout: String, stderr: String) -> ScriptOutcome {
        if status == 0 { return .ok(stdout.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if stderr.contains("(-1743)") { return .notPermitted }
        let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(message.isEmpty ? "The script failed (code \(status))." : message)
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
