import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmAutopilotTools

// MARK: AppContext fakes

@MainActor final class FakeHotkeys: HotkeyRegistering {
    private(set) var descriptors: [HotkeyDescriptor] = []
    func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) { descriptors.append(descriptor) }
    func state(of id: HotkeyID) -> HotkeyState { .unbound }
    var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { descriptors.map { ($0, .unbound) } }
    func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
    func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
    func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
    func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken { ObservationToken {} }
}

struct FakeSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@MainActor final class FakePermissions: PermissionChecking {
    func status(_ permission: Permission) -> PermissionStatus { .granted }
    func request(_ permission: Permission) {}
    func openSystemSettings(for permission: Permission) {}
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor final class FakeCommandBar: CommandBarHosting {
    func register(_ provider: any CommandProvider) {}
    func unregister(providerID: String) {}
    func show(prefill: String?) {}
    func hide() {}
    var isVisible: Bool { false }
}

@MainActor final class FakeConfirm: ConfirmationPresenting {
    func confirm(_ request: ConfirmationRequest) async -> Bool { false }
}

@MainActor final class FakeKeystrokes: KeystrokePosting {
    private(set) var posted = 0
    func post(_ keystroke: SyntheticKeystroke) throws { posted += 1 }
}

@MainActor final class FakeFileSearch: FileSearching {
    func search(predicate: String, scopes: [URL], limit: Int) async -> [FileHit] { [] }
    func live(predicate: String, scopes: [URL], limit: Int) -> AsyncStream<[FileHit]> { AsyncStream { $0.finish() } }
}

@MainActor final class FakePower: PowerStateProviding {
    var source: PowerSource { .ac }
    var isLowPowerMode: Bool { false }
    var isScreenAsleepOrLocked: Bool { false }
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor func makeTestContext(settings: SettingsStore, hotkeys: FakeHotkeys = FakeHotkeys(),
                                autopilot: (any AutopilotControlling)? = nil) -> AppContext {
    AppContext(hotkeys: hotkeys, settings: settings, secrets: FakeSecrets(), permissions: FakePermissions(),
               commandBar: FakeCommandBar(), confirm: FakeConfirm(), keystrokes: FakeKeystrokes(),
               pasteboardGuard: PasteboardGuard(), fileSearch: FakeFileSearch(), power: FakePower(), log: Log(),
               autopilot: autopilot)
}

// MARK: Catalogue

@MainActor @Suite struct CatalogTests {
    let h = ToolHarness()

    static let expectedOrder = [
        "calendar_find", "calendar_create_event", "reminders_find", "reminders_create_list", "reminders_create",
        "files_list", "files_search", "files_stat", "files_read_text",
        "files_make_folder", "files_move", "files_rename", "files_copy", "files_zip", "files_trash",
        "apps_open", "documents_open", "urls_open", "finder_selection", "frontmost_document",
        "mail_find", "mail_create_draft", "mail_create_reply_draft", "messages_create_draft", "notes_create",
        "safari_tabs", "safari_tab_text", "music_play_playlist", "music_pause",
        "verbs_list", "verb_run", "shortcuts_run", "contacts_find", "places_resolve", "places_remember",
    ]

    @Test func theCatalogueIsInTheFixedOrder() {
        #expect(h.tools.map(\.name) == Self.expectedOrder)
        #expect(Set(h.tools.map(\.name)).count == h.tools.count)
    }

    @Test func everyToolIsTierOneWithADescription() {
        for tool in h.tools {
            #expect(tool.tier == .directAPI, "\(tool.name)")
            #expect(!tool.description.isEmpty && tool.description.count < 700, "\(tool.name)")
            #expect(tool.definition["strict"] == true && tool.definition["name"]?.stringValue == tool.name)
        }
    }

    /// Every object in a schema, at any depth, declares each property as required and refuses extras.
    private func checkStrict(_ schema: JSON, path: String) {
        guard case .object(let fields) = schema else { return }
        let types: [String] = {
            if let one = fields["type"]?.stringValue { return [one] }
            return fields["type"]?.arrayValue?.compactMap(\.stringValue) ?? []
        }()
        if types.contains("object") {
            let properties = fields["properties"]?.objectValue ?? [:]
            let required = Set((fields["required"]?.arrayValue ?? []).compactMap(\.stringValue))
            #expect(fields["additionalProperties"] == false, "\(path): additionalProperties")
            #expect(required == Set(properties.keys), "\(path): required must list every property")
            for (key, value) in properties { checkStrict(value, path: "\(path).\(key)") }
        }
        if let items = fields["items"] { checkStrict(items, path: "\(path)[]") }
    }

    @Test func everySchemaIsStrict() {
        for tool in h.tools {
            #expect(tool.inputSchema["type"]?.stringValue == "object", "\(tool.name)")
            checkStrict(tool.inputSchema, path: tool.name)
        }
    }

    @Test func effectClassesMatchTheSpecTable() {
        let expected: [String: ToolEffect] = [
            "calendar_find": .read, "calendar_create_event": .localReversible,
            "reminders_find": .read, "reminders_create_list": .localReversible, "reminders_create": .localReversible,
            "files_list": .read, "files_search": .read, "files_stat": .read, "files_read_text": .read,
            "files_make_folder": .localReversible, "files_move": .localReversible, "files_rename": .localReversible,
            "files_copy": .localReversible, "files_zip": .localReversible, "files_trash": .destructive,
            "apps_open": .localReversible, "documents_open": .localReversible, "urls_open": .localReversible,
            "finder_selection": .read, "frontmost_document": .read,
            "mail_find": .read, "mail_create_draft": .localReversible, "mail_create_reply_draft": .localReversible,
            "messages_create_draft": .localReversible, "notes_create": .localReversible,
            "safari_tabs": .read, "safari_tab_text": .read,
            "music_play_playlist": .localReversible, "music_pause": .localReversible,
            "verbs_list": .read, "verb_run": .localReversible, "shortcuts_run": .outward,
            "contacts_find": .read, "places_resolve": .read, "places_remember": .settings,
        ]
        for tool in h.tools { #expect(tool.effect == expected[tool.name], "\(tool.name)") }
        #expect(Set(expected.keys) == Set(h.tools.map(\.name)))
    }

    @Test func noToolIsBlockedOrSendsAnything() {
        for tool in h.tools {
            #expect(tool.effect != .blocked)
            #expect(!tool.name.contains("send") && !tool.name.contains("post") && !tool.name.contains("submit"))
        }
    }

    @Test func readToolsThatReturnOutsideTextMarkItUntrusted() async {
        h.apps.queue("")
        let mail = await h.run("mail_find", ["sender": .null, "subject": .null, "since": .null, "limit": .null])
        h.apps.queue("")
        let tabs = await h.run("safari_tabs", [:])
        let list = await h.run("files_list", ["folder": .string(h.area.desktop.path), "limit": .null])
        let find = await h.run("calendar_find", ["start": "2026-12-01", "end": "2026-12-02", "query": .null])
        for out in [mail, tabs, list, find] { #expect(out.untrusted && out.source != nil) }
    }

    @Test func describeNeverChangesAnything() {
        let before = h.area.names(in: h.area.desktop)
        for tool in h.tools { _ = tool.describe(input: [:]) }
        #expect(h.area.names(in: h.area.desktop) == before && h.journal.all.isEmpty && h.apps.sent.isEmpty && h.workspace.log.isEmpty)
    }

    @Test func everyToolTakesAnEmptyOrNonsenseInputWithoutCrashing() async {
        for tool in h.tools {
            let out = await tool.run(input: [:], scope: callContext(h.area.scope, journal: h.journal))
            _ = out
            let junk = await tool.run(input: ["nonsense": 1], scope: callContext(h.area.scope, journal: h.journal))
            _ = junk
        }
        #expect(h.journal.all.isEmpty && h.workspace.log.isEmpty)
    }
}

@MainActor @Suite struct ToolsFeatureTests {
    private func makeFeature(_ h: ToolHarness) -> (AutopilotToolsFeature, AppContext) {
        let context = makeTestContext(settings: h.settings)
        let feature = AutopilotToolsFeature(context: context) { _, origin in
            var deps = h.dependencies
            deps.origin = origin
            return deps
        }
        return (feature, context)
    }

    @Test func startRegistersTheCatalogueAndStopRemovesIt() {
        let h = ToolHarness()
        let (feature, context) = makeFeature(h)
        #expect(context.autopilotTools.tools.isEmpty)
        feature.start()
        #expect(context.autopilotTools.tools.map(\.name) == CatalogTests.expectedOrder)
        feature.start()
        #expect(context.autopilotTools.tools.count == CatalogTests.expectedOrder.count)
        feature.stop()
        #expect(context.autopilotTools.tools.isEmpty)
    }

    private struct ForeignTool: AutopilotTool {
        let name = "ax_snapshot"
        let description = "tier 2 tool from the engine"
        let inputSchema: JSON = ["type": "object", "properties": [:], "required": [], "additionalProperties": false]
        let tier = AutopilotTier.accessibility
        let effect = ToolEffect.read
        func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput { AutopilotToolOutput(content: "") }
    }

    @Test func stopLeavesOtherTargetsToolsAlone() {
        let h = ToolHarness()
        let (feature, context) = makeFeature(h)
        context.autopilotTools.register(ForeignTool())
        feature.start()
        #expect(context.autopilotTools.tools.count == CatalogTests.expectedOrder.count + 1)
        feature.stop()
        #expect(context.autopilotTools.tools.map(\.name) == ["ax_snapshot"])
    }

    @Test func theFeatureAddsNoCommandRowsAndTheSharedID() {
        let h = ToolHarness()
        let (feature, _) = makeFeature(h)
        #expect(AutopilotToolsFeature.id == .autopilot)
        #expect(feature.commandProviders.isEmpty && feature.menuItems().isEmpty && feature.makeSettingsView() == nil)
    }

    @Test func theOriginNotificationNameMatchesTheOneTheUIPosts() {
        // QalmAutopilotUI posts "dev.qalm.autopilot.taskOrigin"; the two targets share only Core, so each pins the string.
        #expect(TaskOriginTracker.notificationName.rawValue == "dev.qalm.autopilot.taskOrigin")
    }

    @Test func theOriginNotificationIsOnlyHeardWhileRunning() {
        let h = ToolHarness()
        let (feature, _) = makeFeature(h)
        feature.start()
        NotificationCenter.default.post(name: TaskOriginTracker.notificationName, object: nil, userInfo: ["pid": 99, "bundleID": "x"])
        feature.stop()
        NotificationCenter.default.post(name: TaskOriginTracker.notificationName, object: nil, userInfo: ["pid": 100])
        #expect(h.origin.origin == nil)
    }
}
