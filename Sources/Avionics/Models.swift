import AppKit
import AvionicsCore
import Observation
import ServiceManagement

/// Live Accessibility and Screen Recording status. Create one per window: while it is alive the
/// permission centre polls once a second, and it stops when the model is released.
@MainActor @Observable final class PermissionsModel {
    var accessibility: Bool
    var screenRecording: Bool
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

    func request(_ permission: Permission) { checker.request(permission) }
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
    @ObservationIgnored private var token: ObservationToken?

    init(hotkeys: any HotkeyRegistering, center: HotkeyCenter?) {
        self.hotkeys = hotkeys
        center?.revalidateAll()
        reload()
        token = hotkeys.observeStates { [weak self] _, _ in self?.reload() }
    }

    func reload() {
        rows = hotkeys.all.map { Row(descriptor: $0.descriptor, state: $0.state) }
    }

    func rows(for feature: FeatureID) -> [Row] { rows.filter { $0.descriptor.feature == feature } }

    var conflictCount: Int { rows.filter { $0.state.isConflict }.count }

    /// Tries to bind `combo`. A refusal keeps the old binding and records the reason.
    func attempt(_ id: HotkeyID, _ combo: KeyCombo) {
        if let conflict = hotkeys.validate(combo, for: id) {
            rejections[id] = "\(combo.displayString): \(conflict.message)"
            return
        }
        if case .conflict(_, let conflict) = hotkeys.rebind(id, to: combo) {
            rejections[id] = "\(combo.displayString): \(conflict.message)"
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
}

/// Launch at login through `SMAppService.mainApp`.
@MainActor @Observable final class LoginItemModel {
    private(set) var status: SMAppService.Status
    var error: String?

    init() { status = SMAppService.mainApp.status }

    var isOn: Bool { status == .enabled || status == .requiresApproval }

    func refresh() { status = SMAppService.mainApp.status }

    func setEnabled(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = "Could not change the login item: \(error.localizedDescription)"
        }
        refresh()
    }
}

@MainActor @Observable final class SettingsNav {
    var tab: SettingsTab = .general
}

@MainActor @Observable final class OnboardingNav {
    var step: OnboardingStep = .welcome
}
