import Foundation
import QalmCore
@testable import qalm

// Fakes for an AppContext that touches nothing real: no Keychain, no pasteboard, no settings
// file, no Carbon hotkeys.

@MainActor final class FakeSettings: SettingsStoring {
    var values: [String: Any] = [:]
    func get<V>(_ key: SettingKey<V>) -> V { values[key.name] as? V ?? key.defaultValue }
    func set<V>(_ key: SettingKey<V>, _ value: V) { values[key.name] = value }
    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken { ObservationToken {} }
}

/// Hotkeys with fixed states, as the cheat sheet and Settings read them.
@MainActor final class FakeHotkeys: HotkeyRegistering {
    var entries: [(descriptor: HotkeyDescriptor, state: HotkeyState)] = []
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) {
        entries.append((descriptor, descriptor.defaultCombo.map { .active($0) } ?? .unbound))
    }
    func state(of id: HotkeyID) -> HotkeyState { entries.first { $0.descriptor.id == id }?.state ?? .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { entries }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { state(of: id) }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { state(of: id) }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken { ObservationToken {} }

    /// A representative set of v2 bindings (Control-Option plus one key) and two without a key.
    static func sample() -> FakeHotkeys {
        let hotkeys = FakeHotkeys()
        let co: ModifierSet = [.control, .option]
        let bound: [(String, String, FeatureID, UInt32)] = [
            ("launcher.toggle", "Open the command bar", .launcher, KeyCode.space),
            ("clipboard.history", "Clipboard history", .clipboard, KeyCode.v),
            ("claude.chat", "Chat with Claude", .claude, KeyCode.c),
            ("claude.selection", "Claude on the selection", .claude, KeyCode.a),
            ("windows.leftHalf", "Window: left half", .windows, KeyCode.leftArrow),
            ("windows.rightHalf", "Window: right half", .windows, KeyCode.rightArrow),
            ("windows.topHalf", "Window: top half", .windows, KeyCode.upArrow),
            ("windows.bottomHalf", "Window: bottom half", .windows, KeyCode.downArrow),
            ("windows.maximize", "Window: maximise", .windows, KeyCode.returnKey),
            ("windows.switcher", "Window switcher", .windows, KeyCode.tab),
            ("telemetry.dashboard", "Telemetry dashboard", .telemetry, KeyCode.d),
            ("control.panel", "Quick controls", .control, KeyCode.q),
        ]
        for (id, title, feature, key) in bound {
            hotkeys.declare(HotkeyDescriptor(id: HotkeyID(rawValue: id), title: title, feature: feature,
                                             defaultCombo: KeyCombo(keyCode: key, modifiers: co))) {}
        }
        for (id, title, feature) in [("time.panel", "Plan & time", FeatureID.time), ("capture.text", "Text from screen", .capture)] {
            hotkeys.declare(HotkeyDescriptor(id: HotkeyID(rawValue: id), title: title, feature: feature, defaultCombo: nil)) {}
        }
        return hotkeys
    }
}

@MainActor final class FakePermissions: PermissionChecking {
    var statuses: [Permission: PermissionStatus] = [:]
    func status(_ permission: Permission) -> PermissionStatus { statuses[permission] ?? .granted }
    func request(_ permission: Permission) {}
    func openSystemSettings(for permission: Permission) {}
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakeCommandBar: CommandBarHosting {
    var isVisible = false
    func register(_ provider: any CommandProvider) {}
    func unregister(providerID: String) {}
    func show(prefill: String?) {}
    func hide() {}
}

@MainActor final class FakeConfirm: ConfirmationPresenting {
    func confirm(_ request: ConfirmationRequest) async -> Bool { false }
}

@MainActor final class FakeKeystrokes: KeystrokePosting {
    func post(_ keystroke: SyntheticKeystroke) throws {}
}

@MainActor final class FakeFileSearch: FileSearching {
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] { [] }
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> { AsyncStream { $0.finish() } }
}

@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource = .ac
    var isLowPowerMode = false
    var isScreenAsleepOrLocked = false
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
}

struct FakeSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

/// A shell environment over fakes, with no features running.
@MainActor func makeShellEnvironment(permissions: FakePermissions = FakePermissions()) -> ShellEnvironment {
    let settings = FakeSettings()
    let context = AppContext(hotkeys: FakeHotkeys.sample(), settings: settings, secrets: FakeSecrets(),
                             permissions: permissions, commandBar: FakeCommandBar(), confirm: FakeConfirm(),
                             keystrokes: FakeKeystrokes(), pasteboardGuard: PasteboardGuard(),
                             fileSearch: FakeFileSearch(), power: FakePower(), log: Log(),
                             settingsDirectory: FileManager.default.temporaryDirectory
                                 .appendingPathComponent("qalm-shell-tests-\(UUID().uuidString)"))
    return ShellEnvironment(context: context, features: [])
}
