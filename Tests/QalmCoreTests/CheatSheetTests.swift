import AppKit
import Foundation
import SwiftUI
import Testing
@testable import QalmCore

private let co: ModifierSet = [.control, .option]

@MainActor @Suite struct CheatSheetTests {
    let settings = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
    let registrar = FakeRegistrar()

    func makeCenter(system: [SystemShortcut] = []) -> HotkeyCenter {
        HotkeyCenter(settings: settings, systemShortcuts: FakeSystemShortcuts(entries: system),
                     registrar: registrar, observeWorkspace: false)
    }

    /// A slice of the v2 declarations (spec 2.1), as the features declare them.
    func declare(_ center: HotkeyCenter) {
        let list: [(HotkeyID, String, FeatureID, KeyCombo?)] = [
            ("launcher.toggle", "Command bar", .launcher, .k(KeyCode.space, co)),
            ("claude.invoke", "Claude", .claude, .k(KeyCode.a, co)),
            ("claude.chat", "Claude chat", .claude, nil),
            ("windows.switcher", "Window switcher", .windows, .k(KeyCode.tab, co)),
            ("windows.switcherBack", "Window switcher, backward", .windows, .k(KeyCode.tab, [.control, .option, .shift])),
            ("windows.leftHalf", "Left half", .windows, .k(KeyCode.leftArrow, co)),
            ("windows.maximize", "Maximize", .windows, .k(KeyCode.returnKey, co)),
            ("windows.firstThird", "First third", .windows, nil),
            ("windows.topLeft", "Top left quarter", .windows, nil),
            ("telemetry.dashboard", "Telemetry dashboard", .telemetry, .k(KeyCode.d, co)),
            ("shell.cheatSheet", "Shortcut cheat sheet", .launcher, nil),
        ]
        for (id, title, feature, combo) in list {
            center.declare(HotkeyDescriptor(id: id, title: title, feature: feature, defaultCombo: combo)) {}
        }
    }

    // MARK: Rows from descriptors

    @Test func listsExactlyTheDeclaredHotkeysSplitByBinding() {
        let center = makeCenter()
        declare(center)
        let sheet = CheatSheet.make(center.all)
        #expect(sheet.bound.map(\.id.rawValue) == ["launcher.toggle", "claude.invoke", "windows.switcher",
                                                   "windows.switcherBack", "windows.leftHalf", "windows.maximize",
                                                   "telemetry.dashboard"])
        #expect(sheet.unbound.map(\.id.rawValue) == ["claude.chat", "windows.firstThird", "windows.topLeft", "shell.cheatSheet"])
        #expect(Set((sheet.bound + sheet.unbound).map(\.id)) == Set(center.descriptors.map(\.id)))
        #expect(sheet.bound.allSatisfy { $0.status == .active })
        #expect(sheet.row("windows.maximize")?.keycaps == ["⌃", "⌥", "⏎"])
        #expect(sheet.row("windows.switcherBack")?.keycaps == ["⌃", "⌥", "⇧", "Tab"])
    }

    @Test func aConflictCarriesItsReason() {
        let system = [SystemShortcut(keyCode: KeyCode.space, carbonModifiers: co.carbonFlags, enabled: true)]
        let center = makeCenter(system: system)
        declare(center)
        let sheet = CheatSheet.make(center.all)
        let row = sheet.row("launcher.toggle")
        #expect(row?.combo == .k(KeyCode.space, co))
        #expect(row?.isConflict == true)
        guard case .conflict(_, let conflict) = center.state(of: "launcher.toggle") else {
            Issue.record("expected a conflict")
            return
        }
        #expect(row?.status == .conflict(conflict.message))
        #expect(sheet.conflictCount == 1)
    }

    @Test func disabledAndSuspendedStatesShow() {
        let center = makeCenter()
        declare(center)
        settings.set(.featureEnabled(.telemetry), false)
        settings.set(.hotkeyPassthrough, ["claude.invoke": ["com.example.Editor"]])
        center.frontmostApplicationChanged(bundleID: "com.example.Editor")
        let sheet = CheatSheet.make(center.all)
        #expect(sheet.row("telemetry.dashboard")?.status == .featureOff)
        #expect(sheet.row("claude.invoke")?.status == .suspended)
    }

    @Test func whatChangedComparesWithTheV1Defaults() {
        let center = makeCenter()
        declare(center)
        let sheet = CheatSheet.make(center.all, v1Defaults: HotkeyPreset.v1Defaults)
        // Moved: ⌃⌥⌘Space → ⌃⌥Space.
        #expect(sheet.row("launcher.toggle")?.previous == KeyCombo(keyCode: KeyCode.space, modifiers: [.control, .option, .command]))
        // Unchanged: no previous.
        #expect(sheet.row("windows.leftHalf")?.previous == nil)
        // Lost their key: first third (was ⌃⌥D), top left (was ⌃⌥U), chat (was ⌃⌥⌘C).
        #expect(Set(sheet.lostTheirKey.map(\.id.rawValue)) == ["windows.firstThird", "windows.topLeft", "claude.chat"])
        // New actions have no v1 key and are not "changed".
        #expect(sheet.row("telemetry.dashboard")?.previous == nil)
        #expect(sheet.changes.count == 4)
    }

    @Test func afterTheLegacyPresetNothingDiffersFromV1() {
        let center = makeCenter()
        declare(center)
        center.applyPreset(.v1Legacy)
        let sheet = CheatSheet.make(center.all, v1Defaults: HotkeyPreset.v1Defaults)
        #expect(sheet.changes.isEmpty)
        #expect(sheet.row("windows.firstThird")?.combo == .k(KeyCode.d, co))
        #expect(sheet.row("telemetry.dashboard")?.combo == nil)
    }

    // MARK: Footer keys

    @Test func prefixKeysFollowTheSpecOrderAndTheLiveState() {
        let center = makeCenter()
        declare(center)
        #expect(CheatSheet.prefixKeys(center.all) == ["Space", "A", "Tab", "D", "←", "⏎"])
        // A rebind off the prefix drops the key; a conflict too.
        center.rebind("claude.invoke", to: .k(KeyCode.a, [.control, .option, .command]))
        settings.set(.featureEnabled(.telemetry), false)
        #expect(CheatSheet.prefixKeys(center.all) == ["Space", "Tab", "←", "⏎"])
    }

    @Test func fullV2StripMatchesTheSpec() {
        let center = makeCenter()
        let keys: [(HotkeyID, UInt32)] = [
            ("launcher.toggle", KeyCode.space), ("claude.invoke", KeyCode.a), ("clipboard.history", KeyCode.v),
            ("windows.switcher", KeyCode.tab), ("telemetry.dashboard", KeyCode.d), ("scale.toggle", KeyCode.s),
            ("autopilot.panel", KeyCode.p), ("windows.leftHalf", KeyCode.leftArrow), ("windows.rightHalf", KeyCode.rightArrow),
            ("windows.topHalf", KeyCode.upArrow), ("windows.bottomHalf", KeyCode.downArrow),
            ("windows.maximize", KeyCode.returnKey), ("windows.center", KeyCode.c),
        ]
        for (id, code) in keys.reversed() {
            center.declare(HotkeyDescriptor(id: id, title: id.rawValue, feature: .windows, defaultCombo: .k(code, co))) {}
        }
        #expect(CheatSheet.prefixKeys(center.all) == ["Space", "A", "V", "Tab", "D", "S", "P", "←", "→", "↑", "↓", "⏎", "C"])
    }

    // MARK: Command bar

    @Test func queryMatching() {
        for query in ["keys", "KEY", "shortcuts", "short", "help", "he", "cheat", "cheat sheet", "Shortcut Cheat", "  help "] {
            #expect(CheatSheet.score(query: query) == 0.95, "\(query)")
        }
        #expect(CheatSheet.score(query: "") == nil)
        #expect(CheatSheet.score(query: "   ") == nil)
        #expect(CheatSheet.score(query: "safari") == nil)
        // One letter is not a prefix match (it would bury every other result).
        #expect((CheatSheet.score(query: "h") ?? 0) < 0.95)
        // A fuzzy title match ranks like other commands.
        let fuzzy = CheatSheet.score(query: "scs")
        #expect(fuzzy != nil && fuzzy! >= 0.5 && fuzzy! < 0.95)
    }

    @Test func providerYieldsTheRowAndOpensTheSheet() async {
        var opened = 0
        let provider = CheatSheetCommandProvider { opened += 1 }
        #expect(provider.item(for: "") == nil)
        let item = provider.item(for: "keys")
        #expect(item?.title == "Shortcut Cheat Sheet")
        #expect(item?.score == 0.95)
        var rows: [[CommandItem]] = []
        for await snapshot in provider.results(for: CommandQuery(text: "cheat", sequence: 1)) { rows.append(snapshot) }
        #expect(rows.count == 1 && rows[0].count == 1)
        let bar = CommandBarController()
        let outcome = await item!.action(CommandContext(query: CommandQuery(text: "keys", sequence: 1), host: bar, targetApp: nil))
        #expect(opened == 1)
        if case .dismiss = outcome {} else { Issue.record("expected dismiss") }
    }
}


@MainActor @Suite struct HotkeyConflictWordingTests {
    @Test func aDuplicateNamesTheOtherShortcutNotItsID() {
        let conflict = HotkeyConflict.duplicateInQalm("launcher.toggle")
        #expect(conflict.explanation(titleOf: { $0 == "launcher.toggle" ? "Command bar" : nil }) == "Already used by Command bar")
        // Without a registry to ask, still no internal ID.
        #expect(conflict.message == "Already used by another qalm shortcut")
        #expect(!conflict.message.contains("launcher"))
    }

    @Test func theCheatSheetShowsTheTitle() {
        let combo = KeyCombo.k(KeyCode.space, co)
        let all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] = [
            (HotkeyDescriptor(id: "launcher.toggle", title: "Command bar", feature: .launcher, defaultCombo: combo), .active(combo)),
            (HotkeyDescriptor(id: "scale.toggle", title: "Scale", feature: .scale, defaultCombo: combo),
             .conflict(combo, .duplicateInQalm("launcher.toggle"))),
        ]
        let row = CheatSheet.make(all).row("scale.toggle")
        #expect(row?.status == .conflict("Already used by Command bar"))
    }
}
