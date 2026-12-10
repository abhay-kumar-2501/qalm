import AppKit
import os
import QalmCore
import Observation
import ServiceManagement

/// Live Accessibility and Screen Recording status. Create one per window: while it is alive the
/// permission centre polls once a second, and it stops when the model is released.
@MainActor @Observable final class PermissionsModel {
    var accessibility: Bool
    var screenRecording: Bool
    /// Screen Recording was asked for and still reads "not granted": macOS only applies a new
    /// grant to a process that starts afterwards, so the row offers "Quit & Reopen qalm".
    private(set) var screenRecordingAsked = false
    @ObservationIgnored private let checker: any PermissionChecking
    @ObservationIgnored private var token: ObservationToken?

    init(_ checker: any PermissionChecking) {
        self.checker = checker
        accessibility = checker.status(.accessibility) == .granted
        screenRecording = checker.status(.screenRecording) == .granted
        token = checker.observe { [weak self] _, _ in self?.refresh() }
    }

    func refresh() {
        accessibility = checker.status(.accessibility) == .granted
        screenRecording = checker.status(.screenRecording) == .granted
    }

    func request(_ permission: Permission) {
        checker.request(permission)
        if permission == .screenRecording { screenRecordingAsked = true }
        refresh()
    }

    /// Starts a fresh copy of qalm from the same app, then quits this one. Outside an app bundle
    /// (a development run) it only quits.
    func quitAndReopen() {
        let path = Bundle.main.bundlePath
        if path.hasSuffix(".app") {
            // Waits for this process to exit, then opens the app once (no `-n`, so never two copies).
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "while kill -0 $1 2>/dev/null; do sleep 0.1; done; /usr/bin/open \"$0\"",
                                 path, String(ProcessInfo.processInfo.processIdentifier)]
            try? process.run()
        }
        NSApp.terminate(nil)
    }

    func openSettings(_ permission: Permission) { checker.openSystemSettings(for: permission) }
}

/// Hotkey rows with live state, plus the reason for the last refused rebind.
@MainActor @Observable final class ShortcutsModel {
    struct Row: Identifiable {
        let descriptor: HotkeyDescriptor
        let state: HotkeyState
        var id: HotkeyID { descriptor.id }
    }

    private(set) var rows: [Row] = []
    var rejections: [HotkeyID: String] = [:]
    @ObservationIgnored private let hotkeys: any HotkeyRegistering
    @ObservationIgnored private let center: HotkeyCenter?
    @ObservationIgnored private var token: ObservationToken?

    init(hotkeys: any HotkeyRegistering, center: HotkeyCenter?) {
        self.hotkeys = hotkeys
        self.center = center
        center?.revalidateAll()
        reload()
        token = hotkeys.observeStates { [weak self] _, _ in self?.reload() }
    }

    func reload() {
        rows = hotkeys.all.map { Row(descriptor: $0.descriptor, state: $0.state) }
    }

    /// The name the user sees for a shortcut, for messages that mention another one.
    func title(of id: HotkeyID) -> String? { hotkeys.all.first { $0.descriptor.id == id }?.descriptor.title }

    func rows(for feature: FeatureID) -> [Row] { rows.filter { $0.descriptor.feature == feature } }

    var conflictCount: Int { rows.filter { $0.state.isConflict }.count }

    /// Tries to bind `combo`. A refusal keeps the old binding and records the reason.
    func attempt(_ id: HotkeyID, _ combo: KeyCombo) {
        if let conflict = hotkeys.validate(combo, for: id) {
            rejections[id] = "\(combo.displayString): \(conflict.explanation(titleOf: title(of:)))"
            return
        }
        if case .conflict(_, let conflict) = hotkeys.rebind(id, to: combo) {
            rejections[id] = "\(combo.displayString): \(conflict.explanation(titleOf: title(of:)))"
        } else {
            rejections[id] = nil
        }
        reload()
    }

    func clear(_ id: HotkeyID) {
        hotkeys.rebind(id, to: nil)
        rejections[id] = nil
        reload()
    }

    func reset(_ id: HotkeyID) {
        _ = hotkeys.resetToDefault(id)
        rejections[id] = nil
        reload()
    }

    /// A recorder started or stopped listening: qalm's hotkeys are released meanwhile, so the
    /// recorder can capture a combo qalm already uses instead of the action firing.
    func recordingChanged(_ recording: Bool) {
        if recording { center?.suspendAll() } else { center?.resumeAll() }
    }
}

/// Launch at login through `SMAppService.mainApp`.
@MainActor @Observable final class LoginItemModel {
    private(set) var status: SMAppService.Status
    var error: String?
    @ObservationIgnored private var activeToken: ObservationToken?

    init() {
        status = SMAppService.mainApp.status
        // An approval given in System Settings shows up when the user comes back; no polling.
        activeToken = NotificationObserving.onMain(NSApplication.didBecomeActiveNotification) { [weak self] in
            self?.refresh()
        }
    }

    /// Shown when macOS refuses the change. The cause from macOS goes to the log, not the user.
    static let changeFailedMessage = "Couldn't change this. Try again in System Settings > General > Login Items."
    private static let log = Logger(subsystem: "dev.qalm.qalm", category: "login-item")

    var isOn: Bool { status == .enabled || status == .requiresApproval }

    func refresh() { status = SMAppService.mainApp.status }

    /// "Remove All qalm Data": qalm must not start again at login once its data is gone.
    /// Returns false when macOS refused.
    static func unregisterForRemoval() -> Bool {
        do { try SMAppService.mainApp.unregister(); return true } catch { return SMAppService.mainApp.status == .notRegistered || SMAppService.mainApp.status == .notFound }
    }

    func setEnabled(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            Self.log.error("Login item change failed: \(error.localizedDescription, privacy: .public)")
            self.error = Self.changeFailedMessage
        }
        refresh()
    }
}

@MainActor @Observable final class SettingsNav {
    var tab: SettingsTab = .general
}

@MainActor @Observable final class OnboardingNav {
    var step: OnboardingStep = .welcome
    let apiKey: APIKeyDraftModel

    init(apiKey: APIKeyDraftModel) { self.apiKey = apiKey }
}

/// "Remove All qalm Data". Runs inside the normal quit, after every feature has stopped and the
/// sensor hub has shut down (so nothing is still writing or running), and before settings are saved.
@MainActor enum DataRemoval {
    private static let removalLog = Logger(subsystem: "dev.qalm.qalm", category: "data-removal")

    /// Arms the removal and quits. `applicationWillTerminate` calls `env.afterShutdown`.
    static func quitAndRemove(env: ShellEnvironment) {
        removalLog.notice("qalm: data removal confirmed by user")
        env.afterShutdown = { perform(env: env) }
        NSApp.terminate(nil)
    }

    static func perform(env: ShellEnvironment) {
        let loginItemRemoved = LoginItemModel.unregisterForRemoval()
        var outcome = AppDataRemoval.removeAll(directory: env.context.settingsDirectory, secrets: env.context.secrets)
        outcome.loginItemNotRemoved = !loginItemRemoved
        // Only a deleted folder makes it safe to forget settings in memory (so the save-on-quit does
        // not write the file back). Otherwise they are saved as usual and nothing is half-wiped.
        if outcome.folderRemoved { (env.context.settings as? SettingsStore)?.discardAllWithoutSaving() }
        if !outcome.isComplete || !outcome.movedAsideTo.isEmpty { alert(for: outcome) }
    }

    static func alert(for outcome: AppDataRemoval.Outcome) -> Void {
        let alert = NSAlert()
        alert.messageText = outcome.isComplete ? "qalm data was moved aside" : "qalm couldn't remove everything"
        var lines: [String] = []
        // The Trash was not available, so the data sits at a location we must name exactly.
        for url in outcome.movedAsideTo {
            lines.append("Your qalm data was moved to \(url.path)")
        }
        if !outcome.folderRemoved {
            lines.append("qalm's folder (~/Library/Application Support/qalm) could not be moved to the Trash, so your settings were kept. Move it to the Trash yourself in Finder.")
        }
        if !outcome.temporaryRemoved { lines.append("Some temporary files could not be moved to the Trash.") }
        if !outcome.keysNotRemoved.isEmpty {
            lines.append("Your API key could not be removed. Open Keychain Access, search for dev.qalm.qalm and delete it.")
        }
        if outcome.loginItemNotRemoved {
            lines.append("qalm could not be removed from your login items, so it may still open at login. Turn it off in System Settings > General > Login Items.")
        }
        alert.informativeText = lines.joined(separator: "\n\n") + "\n\nqalm is quitting."
        alert.addButton(withTitle: "Quit")
        NSApp.activate()   // the app is quitting in the background; make sure the alert is seen
        alert.runModal()
    }
}
