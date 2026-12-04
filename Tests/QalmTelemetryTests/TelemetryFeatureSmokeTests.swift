import AppKit
import QalmCore
import Testing
@testable import QalmTelemetry

@MainActor @Suite struct TelemetryFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(TelemetryFeature.id == .telemetry)
    }

    func feature(_ h: Harness, runner: FakeRunner = FakeRunner(.hang)) -> TelemetryFeature {
        TelemetryFeature(context: h.context, runner: runner, pasteboard: RecordingPasteboard(),
                         displayModes: FakeDisplayModes())
    }

    @Test func declaresTheDashboardHotkeyAndTwoUnboundOnes() throws {
        let h = Harness()
        _ = feature(h)
        let byID = Dictionary(uniqueKeysWithValues: h.hotkeys.descriptors.map { ($0.id, $0) })
        let dashboard = try #require(byID["telemetry.dashboard"])
        #expect(dashboard.feature == .telemetry)
        #expect(dashboard.defaultCombo == KeyCombo(keyCode: KeyCode.d, modifiers: [.control, .option]))
        #expect(byID["telemetry.networkTest"]?.defaultCombo == nil)
        #expect(byID["telemetry.specCard"]?.defaultCombo == nil)
        #expect(byID.count == 3)
    }

    @Test func initStartsNothing() {
        let h = Harness(catalog: Catalog.small)
        _ = feature(h)
        #expect(h.commandBar.providers.isEmpty)
        #expect(h.context.verbs.all.isEmpty)
        #expect(h.hub.activeSubscriptions.isEmpty)
    }

    @Test func startRegistersVerbsAndCommandsAndOnePassiveSubscription() throws {
        let h = Harness(catalog: Catalog.small)
        let f = feature(h)
        f.start()
        #expect(Set(h.context.verbs.all.map(\.id)) == ["telemetry.networkTest", "telemetry.specCard"])
        try VerbSignatureSync.check(h.context.verbs.all, prefix: "telemetry.")
        #expect(h.commandBar.providers.map(\.id) == ["telemetry"])
        #expect(f.commandProviders.count == 1)
        #expect(h.hub.activeSubscriptions.map(\.demand) == [.passive], "no dashboard, so nothing above passive")
        #expect(h.hub.load.timedTiers.isEmpty)
        #expect(f.menuItems().map(\.title) == ["Mac Stats", "Network Test", "Spec Card…"])
        // One name everywhere the dashboard shows: the menu row, its shortcut lookup and its hotkey title.
        #expect(StatusMenuLayout.hotkeyByTitle["Mac Stats"] == "telemetry.dashboard")
        #expect(h.hotkeys.descriptors.first { $0.id == "telemetry.dashboard" }?.title == "Mac Stats dashboard")
    }

    @Test func stopRemovesEverything() {
        let h = Harness(catalog: Catalog.small)
        let f = feature(h)
        f.start()
        f.stop()
        #expect(h.context.verbs.all.isEmpty)
        #expect(h.commandBar.providers.isEmpty)
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(f.menuItems().isEmpty)
        #expect(f.commandProviders.isEmpty)
        f.start()   // can start again
        #expect(h.context.verbs.all.count == 2)
    }

    @Test func networkVerbIsOutwardAndRunsOnlyWhenCalled() async {
        let runner = FakeRunner(.output(ProcessOutput(status: 0, standardOutput: Data(NetworkTestTests.sample.utf8))))
        let h = Harness(catalog: [])
        let f = feature(h, runner: runner)
        f.start()
        let verb = h.context.verbs.verb("telemetry.networkTest")
        #expect(verb?.effect([:]) == .outward)
        #expect(runner.calls.isEmpty)
        let outcome = await verb?.run([:], VerbContext(initiator: .user))
        #expect(outcome == .done("↓ 142 Mbit/s, ↑ 22 Mbit/s"))
        #expect(runner.calls.count == 1)
    }

    @Test func networkVerbIsDeclinedWhenTheUserDeclinesOnAMeteredPath() async {
        let runner = FakeRunner(.output(ProcessOutput(status: 0, standardOutput: Data(NetworkTestTests.sample.utf8))))
        let h = Harness(catalog: [Catalog.descriptor("network.isExpensive", .none, history: false)])
        h.hub.publish("network.isExpensive", .flag(true))
        h.confirm.answer = false
        let f = feature(h, runner: runner)
        f.start()
        let outcome = await h.context.verbs.verb("telemetry.networkTest")?.run([:], VerbContext(initiator: .automation(ruleID: "r")))
        #expect(outcome == .declined)
        #expect(runner.calls.isEmpty)
    }

    @Test func specCardVerbIsBenign() {
        let h = Harness()
        let f = feature(h)
        f.start()
        #expect(h.context.verbs.verb("telemetry.specCard")?.effect([:]) == .benign)
    }

    @Test func commandProviderFindsTheThreeEntries() async {
        let h = Harness()
        let provider = TelemetryCommandProvider(dashboard: {}, networkTest: {}, specCard: {})
        func titles(_ text: String) async -> [String] {
            var last: [CommandItem] = []
            for await items in provider.results(for: CommandQuery(text: text, sequence: 1)) { last = items }
            return last.map(\.title)
        }
        _ = h
        #expect(await titles("telemetry").contains("Mac Stats"))
        #expect(await titles("net test").contains("Network Test"))
        #expect(await titles("spec card").contains("Spec Card"))
        #expect(await titles("").isEmpty)
        #expect(await titles("qqqzzz").isEmpty)
    }

    @Test func commandProviderRunsTheMatchingAction() async {
        var calls: [String] = []
        let provider = TelemetryCommandProvider(dashboard: { calls.append("d") }, networkTest: { calls.append("n") },
                                                specCard: { calls.append("s") })
        var items: [CommandItem] = []
        for await batch in provider.results(for: CommandQuery(text: "net test", sequence: 1)) { items = batch }
        let item = items.first { $0.id == "telemetry:net" }
        let host = FakeCommandBar()
        _ = await item?.action(CommandContext(query: CommandQuery(text: "net test", sequence: 1), host: host, targetApp: nil))
        #expect(calls == ["n"])
    }

    @Test func settingsPaneIsOffered() {
        let h = Harness()
        #expect(feature(h).makeSettingsView() != nil)
    }

    @Test func windowLevelMapsToAppKit() {
        #expect(TelemetryWindowLevel.floating.windowLevel == .floating)
        #expect(TelemetryWindowLevel.normal.windowLevel == .normal)
        #expect(MemorySettings().get(.telemetryLevel) == .normal)
        #expect(MemorySettings().get(.telemetryFrame).isEmpty)
    }
}
