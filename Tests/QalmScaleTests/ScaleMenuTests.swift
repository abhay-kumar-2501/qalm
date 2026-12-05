import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmScale

/// The menu bar item for the trackpad scale: it shows the shortcut when it works, and when
/// another app holds ⌃⌥S it still works and says why the shortcut is missing.
@MainActor @Suite struct ScaleMenuTests {
    private final class Hotkeys: HotkeyRegistering {
        var declared: [HotkeyDescriptor] = []
        var states: [HotkeyID: HotkeyState] = [:]
        func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) { declared.append(descriptor) }
        func state(of id: HotkeyID) -> HotkeyState { states[id] ?? .unbound }
        var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { declared.map { ($0, state(of: $0.id)) } }
        func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
        func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
        func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
        func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken { ObservationToken {} }
    }
    private struct NoSecrets: SecretStoring {
        func read(account: String) throws -> String? { nil }
        func write(_ value: String, account: String) throws {}
        func delete(account: String) throws {}
    }
    private final class Permissions: PermissionChecking {
        func status(_ permission: Permission) -> PermissionStatus { .denied }
        func request(_ permission: Permission) {}
        func openSystemSettings(for permission: Permission) {}
        func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken { ObservationToken {} }
    }
    private final class Bar: CommandBarHosting {
        var isVisible = false
        func register(_ provider: any CommandProvider) {}
        func unregister(providerID: String) {}
        func show(prefill: String?) {}
        func hide() {}
    }
    private final class Keys: KeystrokePosting { func post(_ keystroke: SyntheticKeystroke) throws {} }
    private final class Confirm: ConfirmationPresenting { func confirm(_ request: ConfirmationRequest) async -> Bool { true } }
    private final class Files: FileSearching {
        func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] { [] }
        func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> { AsyncStream { $0.finish() } }
    }
    private final class Power: PowerStateProviding {
        var source: PowerSource = .ac
        var isLowPowerMode = false
        var isScreenAsleepOrLocked = false
        func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
    }

    private func makeFeature(hotkeys: Hotkeys) -> ScaleFeature {
        ScaleFeature(context: AppContext(
            hotkeys: hotkeys, settings: FakeSettings(), secrets: NoSecrets(), permissions: Permissions(),
            commandBar: Bar(), confirm: Confirm(), keystrokes: Keys(), pasteboardGuard: PasteboardGuard(),
            fileSearch: Files(), power: Power(), log: Log(), settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true)))
    }

    @Test func menuItemShowsTheShortcut() throws {
        let hotkeys = Hotkeys()
        let feature = makeFeature(hotkeys: hotkeys)
        hotkeys.states[ScaleFeature.hotkeyID] = .active(KeyCombo(keyCode: KeyCode.s, modifiers: [.control, .option]))
        let item = try #require(feature.menuItems().first)
        #expect(item.title == "Trackpad Scale")
        #expect(item.keyEquivalent == "s")
        #expect(item.subtitle == nil)
    }

    @Test func conflictedShortcutStillGivesAWorkingItemWithANote() throws {
        let hotkeys = Hotkeys()
        let feature = makeFeature(hotkeys: hotkeys)
        hotkeys.states[ScaleFeature.hotkeyID] = .conflict(KeyCombo(keyCode: KeyCode.s, modifiers: [.control, .option]),
                                                          .registrationFailed(osStatus: -9878))
        let items = feature.menuItems()
        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect(item.title == "Trackpad Scale")
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.subtitle == MenuShortcut.note(for: .registrationFailed(osStatus: -9878)))
        #expect(item.isEnabled && item.action != nil && item.target != nil)
    }
}
