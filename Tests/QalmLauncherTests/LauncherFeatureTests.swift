import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmLauncher

@MainActor struct LauncherFeatureTests {
    @MainActor private struct Rig {
        let hotkeys = FakeHotkeys()
        let settings = FakeSettings()
        let workspace = FakeWorkspace()
        let runner = FakeScriptRunner()
        let presenter = FakeOutputPresenter()
        let verbs = VerbRegistry()
        let context: AppContext
        let feature: LauncherFeature

        init() {
            context = AppContext(hotkeys: hotkeys, settings: settings, secrets: NoSecrets(), permissions: NoPermissions(),
                                 commandBar: MockHost(), confirm: MockConfirm(), keystrokes: MockKeystrokes(),
                                 pasteboardGuard: PasteboardGuard(), fileSearch: MockFileSearch(), power: StaticPower(),
                                 log: Log(), verbs: verbs, settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
            feature = LauncherFeature(context: context, workspace: workspace, scriptRunner: runner,
                                      outputPresenter: presenter, appScopes: [],
                                      scriptFolders: { [] })   // never the user's script folders
        }
    }

    @Test func toggleDefaultsToControlOptionSpace() throws {
        let rig = Rig()
        let descriptor = try #require(rig.hotkeys.declared.first { $0.id == "launcher.toggle" })
        #expect(descriptor.defaultCombo == KeyCombo(keyCode: 49, modifiers: [.control, .option]))
        #expect(descriptor.defaultCombo?.modifiers.contains(.command) == false)
    }

    @Test func menuHasTheCommandBarWithItsShortcut() throws {
        let rig = Rig()
        rig.hotkeys.states["launcher.toggle"] = .active(KeyCombo(keyCode: 49, modifiers: [.control, .option]))
        let items = rig.feature.menuItems()
        let item = try #require(items.first)
        #expect(item.title == "Command Bar")
        #expect(item.keyEquivalent == " " && item.keyEquivalentModifierMask == [.control, .option])
        #expect(item.action != nil && item.target != nil)
    }

    @Test func providersInOrderWithoutSystemCommands() {
        let rig = Rig()
        #expect(rig.feature.commandProviders.map(\.id) == [
            "launcher.calculator", "launcher.units", "launcher.timezones", "launcher.dates", "launcher.currency",
            "launcher.quicklinks", "launcher.scripts", "launcher.emoji",
            "launcher.apps", "launcher.livequeries", "launcher.files",
        ])
        #expect(rig.feature.commandProviders.allSatisfy { $0.feature == .launcher })
    }

    @Test func scriptNamesResolveThroughTheContextWhileTheFeatureRuns() {
        let rig = Rig()
        #expect(rig.context.scriptResolver == nil)
        rig.feature.start()
        #expect(rig.context.scriptResolver != nil)
        #expect(rig.context.scriptResolver?.scriptFileURL(named: "nothing-here") == nil)
        rig.feature.stop()
        #expect(rig.context.scriptResolver == nil)
    }

    @Test func verbsComeAndGoWithTheFeature() throws {
        let rig = Rig()
        #expect(rig.verbs.verbs(of: .launcher).isEmpty)
        rig.feature.start()
        #expect(rig.verbs.verbs(of: .launcher).map(\.id) == ["launcher.runScript", "launcher.openQuicklink", "launcher.openApp"])
        try VerbSignatureSync.check(rig.verbs.verbs(of: .launcher), prefix: "launcher.")
        #expect(rig.verbs.effect(of: "launcher.openQuicklink", ["keyword": .text("gh")]) == .outward)
        #expect(rig.verbs.effect(of: "launcher.openApp", ["app": .text("Safari")]) == .benign)
        #expect(rig.verbs.effect(of: "launcher.runScript", ["script": .text("nothing-here")]) == .destructive)
        rig.feature.stop()
        #expect(rig.verbs.verbs(of: .launcher).isEmpty)
        #expect(rig.presenter.closed == 1)
    }

    @Test func openQuicklinkVerbRuns() async {
        let rig = Rig()
        rig.settings.set(.launcherQuicklinks, [Quicklink(name: "Code", keyword: "gh", urlTemplate: "https://g.test/?q={query}")])
        rig.feature.start()
        defer { rig.feature.stop() }
        let outcome = await rig.verbs.run("launcher.openQuicklink", ["keyword": .text("gh"), "arguments": .text("x y")],
                                          context: VerbContext(initiator: .user))
        #expect(outcome == .done("Opened Code."))
        #expect(rig.workspace.opened.first?.url.absoluteString == "https://g.test/?q=x%20y")
        let missing = await rig.verbs.run("launcher.openQuicklink", [:], context: VerbContext(initiator: .user))
        if case .failed = missing {} else { Issue.record("expected failure") }
    }

    @Test func openAppPicksExactThenFuzzy() {
        let apps = [AppEntry(name: "Safari Technology Preview", path: "/Applications/STP.app", bundleID: "a"),
                    AppEntry(name: "Safari", path: "/Applications/Safari.app", bundleID: "b"),
                    AppEntry(name: "Notes", path: "/System/Applications/Notes.app", bundleID: "c")]
        #expect(LauncherVerbs.bestApp(named: "safari", in: apps)?.bundleID == "b")
        #expect(LauncherVerbs.bestApp(named: "nts", in: apps)?.bundleID == "c")
        #expect(LauncherVerbs.bestApp(named: "zzz", in: apps) == nil)
        #expect(LauncherVerbs.bestApp(named: " ", in: apps) == nil)
    }

    @Test func openAppVerbFailsWithoutAMatch() async {
        let rig = Rig()
        rig.feature.start()
        defer { rig.feature.stop() }
        let outcome = await rig.verbs.run("launcher.openApp", ["app": .text("Nothing")], context: VerbContext(initiator: .user))
        #expect(outcome == .failed("No app named \"Nothing\"."))
        #expect(rig.workspace.launchedApps.isEmpty)
    }

    @Test func reservedPrefixes() {
        for text in ["?x", " :fire", "=", "= 1+1"] { #expect(isReservedPrefixQuery(text), "\(text)") }
        for text in ["fire", "1+1", "emoji fire", ""] { #expect(!isReservedPrefixQuery(text), "\(text)") }
    }
}

private final class NoSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

@MainActor private final class NoPermissions: PermissionChecking {
    func status(_ permission: Permission) -> PermissionStatus { .granted }
    func request(_ permission: Permission) {}
    func openSystemSettings(for permission: Permission) {}
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken { ObservationToken {} }
}

@MainActor private final class StaticPower: PowerStateProviding {
    var source: PowerSource = .ac
    var isLowPowerMode = false
    var isScreenAsleepOrLocked = false
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
}
