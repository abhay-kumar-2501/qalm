import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmClipboard

// Stubs for an AppContext that touches nothing real.

@MainActor private final class StubSettings: SettingsStoring {
    var values: [String: Any] = [:]
    func get<V>(_ key: SettingKey<V>) -> V { values[key.name] as? V ?? key.defaultValue }
    func set<V>(_ key: SettingKey<V>, _ value: V) { values[key.name] = value }
    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor private final class StubHotkeys: HotkeyRegistering {
    var declared: [HotkeyDescriptor] = []
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) { declared.append(descriptor) }
    func state(of id: HotkeyID) -> HotkeyState { .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { declared.map { ($0, .unbound) } }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor private final class StubPermissions: PermissionChecking {
    func status(_ permission: Permission) -> PermissionStatus { .denied }
    func request(_ permission: Permission) {}
    func openSystemSettings(for permission: Permission) {}
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor private final class StubCommandBar: CommandBarHosting {
    var isVisible = false
    private(set) var providers: [String] = []
    func register(_ provider: any CommandProvider) { providers.append(provider.id) }
    func unregister(providerID: String) { providers.removeAll { $0 == providerID } }
    func show(prefill: String?) {}
    func hide() {}
}

@MainActor private final class StubKeystrokes: KeystrokePosting {
    func post(_ keystroke: SyntheticKeystroke) throws {}
}

@MainActor private final class StubConfirmer: ConfirmationPresenting {
    func confirm(_ request: ConfirmationRequest) async -> Bool { true }
}

@MainActor private final class StubFileSearch: FileSearching {
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] { [] }
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> { AsyncStream { $0.finish() } }
}

private struct StubSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@MainActor private func makeContext(hotkeys: StubHotkeys = StubHotkeys()) -> (AppContext, StubCommandBar) {
    let bar = StubCommandBar()
    let context = AppContext(hotkeys: hotkeys, settings: StubSettings(), secrets: StubSecrets(),
                             permissions: StubPermissions(), commandBar: bar, confirm: StubConfirmer(),
                             keystrokes: StubKeystrokes(), pasteboardGuard: PasteboardGuard(), fileSearch: StubFileSearch(),
                             power: FakePower(), log: Log())
    return (context, bar)
}

@MainActor @Suite struct ClipboardVerbTests {
    @Test func historyHotkeyDefaultsToControlOptionV() {
        let hotkeys = StubHotkeys()
        let (context, _) = makeContext(hotkeys: hotkeys)
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = ClipboardFeature(context: context, pasteboard: FakePasteboard(), storeDirectory: directory)
        let descriptor = hotkeys.declared.first { $0.id == "clipboard.history" }
        #expect(descriptor?.defaultCombo == KeyCombo(keyCode: KeyCode.v, modifiers: [.control, .option]))
    }

    private func makeFeature() -> (ClipboardFeature, AppContext, URL, FakePasteboard) {
        let (context, _) = makeContext()
        let directory = makeTempDirectory()
        let pasteboard = FakePasteboard()
        return (ClipboardFeature(context: context, pasteboard: pasteboard, storeDirectory: directory), context, directory, pasteboard)
    }

    @Test func clearHistoryVerbIsRegisteredWhileRunningAndRemovedOnStop() throws {
        let (feature, context, directory, _) = makeFeature()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(context.verbs.verb("clipboard.clearHistory") == nil)
        feature.start()
        let verb = context.verbs.verb("clipboard.clearHistory")
        #expect(verb?.feature == .clipboard)
        #expect(verb?.effect([:]) == .destructive)
        #expect(verb?.parameters.isEmpty == true)
        try VerbSignatureSync.check(context.verbs.all.filter { $0.feature == .clipboard }, prefix: "clipboard.")
        feature.stop()
        #expect(context.verbs.verb("clipboard.clearHistory") == nil)
    }

    @Test func verbReportsTheCountItCleared() async {
        let (context, _) = makeContext()
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Seed the on-disk history first so start() loads real items.
        let seed = ClipboardStore(directory: directory)
        seed.load()
        _ = seed.add(text("one"), source: nil)
        _ = seed.add(text("two"), source: nil)
        let pinned = seed.add(text("keep"), source: nil)
        if let pinned { _ = seed.setPinned(id: pinned.id, true) }
        let feature = ClipboardFeature(context: context, pasteboard: FakePasteboard(), storeDirectory: directory)
        feature.start()
        defer { feature.stop() }
        let verb = context.verbs.verb("clipboard.clearHistory")
        #expect(await verb?.describe([:]) == "Delete 2 unpinned clipboard items; pinned items stay.")
        let outcome = await context.verbs.run("clipboard.clearHistory", [:], context: VerbContext(initiator: .user))
        #expect(outcome == .done("Cleared 2 items."))
        #expect(await verb?.describe([:]) == "Nothing to clear: no unpinned clipboard items.")
    }
}

@MainActor @Suite struct ClipboardHUDTests {
    @Test func panelTextCountsAndHints() {
        #expect(ClipboardPanelText.caption(items: 1) == "1 ITEM")
        #expect(ClipboardPanelText.caption(items: 42) == "42 ITEMS")
        #expect(ClipboardPanelText.context(status: nil, items: 5, pinned: 2) == "SRC pasteboard · 5 kept · 2 pinned")
        #expect(ClipboardPanelText.context(status: "You can pin up to 100 items.", items: 5, pinned: 2).hasPrefix("▲ "))
        #expect(ClipboardPanelText.keyHints.map(\.action) == ["PASTE", "PLAIN", "COPY", "PIN", "DELETE"])
    }

    @Test func panelViewLaysOutInTheHUDKit() {
        let directory = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        store.load()
        _ = store.add(text("hello"), source: SourceApp(bundleID: nil, name: "Editor"))
        let model = ClipboardPanelModel(store: store)
        let hud = HUDEnvironment(settings: nil, observeSystem: false)
        let host = NSHostingView(rootView: ClipboardPanelView(model: model, hud: hud))
        host.frame = NSRect(x: 0, y: 0, width: 580, height: 440)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)
        #expect(model.rows.count == 1)
    }
}
