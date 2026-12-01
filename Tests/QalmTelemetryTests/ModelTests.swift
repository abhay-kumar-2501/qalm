import Foundation
import QalmCore
import Testing
@testable import QalmTelemetry

@MainActor @Suite struct ModelTests {
    @MainActor struct Rig {
        let harness: Harness
        let pasteboard = RecordingPasteboard()
        let model: TelemetryModel
        var hub: FakeSensorHub { harness.hub }

        init(catalog: [MetricDescriptor] = Catalog.small, now: Date = Date()) {
            let harness = Harness(catalog: catalog)
            self.harness = harness
            let hub = harness.hub
            let provider: @MainActor () -> any SensorHubProviding = { hub }
            let sampler = TelemetrySampler(hub: provider, now: { now })
            let network = NetworkTestModel(runner: FakeRunner(.hang), hub: provider, confirm: harness.confirm,
                                           activities: harness.activities)
            let tracker = ChargeTracker(hub: provider, settings: harness.settings, activities: harness.activities,
                                        openBatterySettings: {})
            model = TelemetryModel(sampler: sampler, network: network, advisor: tracker, settings: harness.settings,
                                   pasteboard: pasteboard, displayModes: FakeDisplayModes(),
                                   spec: { SpecCardData.build(hub: hub) }, now: { now })
        }
    }

    @Test func openingSubscribesToTheOverviewAndShuttingDownCancelsIt() {
        let rig = Rig()
        rig.model.open()
        #expect(!rig.hub.activeSubscriptions.isEmpty)
        #expect(rig.hub.activeDemand(for: "battery.power") == .live)
        #expect(rig.hub.activeDemand(for: "cpu.load.total") == .fast)
        rig.model.shutDown()
        #expect(rig.hub.activeSubscriptions.isEmpty)
        #expect(rig.hub.load.timedTiers.isEmpty)
    }

    @Test func pageKeysSelectAndStepAndWrap() {
        let rig = Rig()
        rig.model.open()
        #expect(rig.model.page == .overview)
        rig.model.selectPage(number: 2)
        #expect(rig.model.page == .category(.power))
        rig.model.selectPage(number: 9)
        #expect(rig.model.page == .category(.display))
        rig.model.selectPage(number: 10)   // ⌘10 does not exist
        #expect(rig.model.page == .category(.display))
        rig.model.stepPage(1)
        #expect(rig.model.page == .category(.audioCapture))
        rig.model.select(page: .category(.security))
        rig.model.stepPage(1)
        #expect(rig.model.page == .overview, "stepping past the last page wraps")
        rig.model.stepPage(-1)
        #expect(rig.model.page == .category(.security))
    }

    @Test func changingPageSwapsSubscriptionsToThatPagesMetrics() {
        let rig = Rig()
        rig.model.open()
        rig.model.select(page: .category(.compute))
        let ids = Set(rig.hub.activeSubscriptions.flatMap(\.ids))
        #expect(ids.contains("cpu.load.perCore"))
        #expect(!ids.contains("battery.power"))
        #expect(rig.model.selection == nil)
    }

    @Test func copyPutsExactlyValueThinSpaceUnitOnThePasteboard() {
        let rig = Rig()
        rig.hub.publish("battery.power", .number(21.56))
        rig.model.open()
        rig.model.select(page: .category(.power))
        rig.model.select("battery.power")
        let copied = rig.model.copyFocusedValue()
        #expect(copied == "+21.6\u{2009}W")
        #expect(rig.pasteboard.texts == ["+21.6\u{2009}W"])
    }

    @Test func copyWithNoSelectionDoesNothing() {
        let rig = Rig()
        rig.model.open()
        #expect(rig.model.copyFocusedValue() == nil)
        #expect(rig.pasteboard.texts.isEmpty)
    }

    @Test func loadRunsAnExplicitRefreshOfTheSelection() async {
        let rig = Rig(catalog: Catalog.small + [Catalog.descriptor("system.powerLog", history: false)])
        rig.hub.onDemand["system.powerLog"] = .load
        rig.hub.refreshValues["system.powerLog"] = MetricReading(id: "system.powerLog", value: .text("Sleep 10:00"))
        rig.model.open()
        rig.model.select(page: .category(.system))
        rig.model.select("system.powerLog")
        #expect(rig.model.onDemandTitle == "Load system.powerlog")
        await rig.model.runOnDemand()
        #expect(rig.hub.refreshRequests == [["system.powerLog"]])
        #expect(rig.hub.latest("system.powerLog")?.value.text == "Sleep 10:00")
    }

    @Test func revealShowsTheValueUntilTheSelectionMoves() async {
        let rig = Rig(catalog: Catalog.small + [Catalog.descriptor("system.serial", identifying: true, history: false)])
        rig.hub.onDemand["system.serial"] = .reveal
        rig.hub.publish("system.serial", .text("•••"))
        rig.hub.revealValues["system.serial"] = MetricReading(id: "system.serial", value: .text("C02XYZ"))
        rig.model.open()
        rig.model.select("system.serial")
        #expect(rig.model.onDemandTitle == "Reveal")
        await rig.model.runOnDemand()
        #expect(rig.model.revealedText == "C02XYZ")
        #expect(rig.model.onDemandTitle == "Hide")
        #expect(rig.hub.latest("system.serial")?.value.text == "•••")
        #expect(rig.pasteboard.texts.isEmpty)
        rig.model.select("battery.power")
        #expect(rig.model.revealedText == nil)
        #expect(rig.model.onDemandTitle == nil)
    }

    @Test func copyJSONWritesOneReadingObject() throws {
        let rig = Rig()
        rig.hub.publish("battery.power", .number(21.56))
        rig.model.open()
        rig.model.select("battery.power")
        let json = try #require(rig.model.copyFocusedJSON())
        let decoded = try JSONDecoder().decode(SnapshotDocument.Metric.self, from: Data(json.utf8))
        #expect(decoded.id == "battery.power")
        #expect(decoded.value == .number(21.56))
        #expect(decoded.unit == "W")
        #expect(decoded.source.class == "U")
        #expect(rig.pasteboard.texts == [json])
    }

    @Test func reticleMovesThroughTheVisibleCards() {
        let rig = Rig()
        rig.model.open()
        rig.model.select(page: .category(.power))
        rig.model.columns = 2
        rig.model.moveReticle(.right)
        #expect(rig.model.selection == rig.model.reticleIDs.first)
        rig.model.moveReticle(.right)
        #expect(rig.model.selection == rig.model.reticleIDs[1])
        rig.model.moveReticle(.left)
        #expect(rig.model.selection == rig.model.reticleIDs[0])
    }

    @Test func returnFocusesTheInspectorAndShowsItWhenCollapsed() {
        let rig = Rig()
        rig.model.open()
        rig.model.toggleInspector()
        #expect(!rig.model.inspectorVisible)
        rig.model.focusInspector()
        #expect(rig.model.inspectorVisible)
        #expect(rig.model.selection != nil)
    }

    @Test func spaceFreezesAndUnfreezes() {
        let rig = Rig()
        rig.model.open()
        rig.model.toggleFreeze()
        #expect(rig.model.isFrozen)
        #expect(rig.model.statusContext.contains("Frozen"))
        rig.model.toggleFreeze()
        #expect(!rig.model.isFrozen)
    }

    @Test func filterSwapsTheSubscriptionToTheMatches() {
        let rig = Rig()
        rig.model.open()
        rig.model.setFilter("percore")
        #expect(rig.model.reticleIDs == ["cpu.load.perCore"])
        #expect(Set(rig.hub.activeSubscriptions.flatMap(\.ids)).contains("cpu.load.perCore"))
        rig.model.setFilter("")
        #expect(!rig.model.isFiltering)
    }

    @Test func exportCopyCallsSnapshotOnceAndWritesThePasteboard() async throws {
        let rig = Rig()
        rig.hub.publish("battery.power", .number(21.56))
        rig.hub.publish("system.serial", .text("SERIAL123"))
        rig.model.open()
        rig.model.select(page: .category(.power))
        rig.model.exportOptions = SnapshotOptions(format: .json, scope: .currentPage)
        rig.model.exportPresented = true
        await rig.model.runExport(copy: true)
        #expect(rig.hub.snapshotCount == 1)
        #expect(!rig.model.exportPresented)
        let text = try #require(rig.pasteboard.texts.first)
        let doc = try JSONDecoder().decode(SnapshotDocument.self, from: Data(text.utf8))
        #expect(doc.metrics.map(\.id) == ["battery.power"])
        #expect(!text.contains("SERIAL123"))
    }

    @Test func exportSaveHandsTheTextAndAFileNameToTheSavePanel() async {
        let rig = Rig()
        rig.hub.publish("battery.power", .number(5))
        rig.model.open()
        rig.model.select(page: .category(.power))
        var saved: (String, String)?
        rig.model.save = { text, name in saved = (text, name) }
        rig.model.exportOptions = SnapshotOptions(format: .markdown)
        await rig.model.runExport(copy: false)
        #expect(saved?.1.hasPrefix("qalm-snapshot-") == true)
        #expect(saved?.1.hasSuffix(".md") == true)
        #expect(saved?.0.contains("| Metric | Value | Unit | State | Source |") == true)
        #expect(rig.pasteboard.texts.isEmpty)
    }

    @Test func headerCaptionsComeFromTheSystemLeaves() {
        let rig = Rig()
        rig.hub.publish("system.model", .text("Mac16,12"))
        rig.hub.publish("system.chip", .text("Apple M4"))
        rig.model.open()
        #expect(rig.model.hostCaption == "Mac16,12 · Apple M4")
    }

    @Test func systemStateIsTheWorstLamp() {
        let rig = Rig()
        rig.hub.publish("battery.percent", .number(8))
        rig.model.open()
        #expect(rig.model.systemState == .warning)
        rig.hub.publish("battery.percent", .number(80))
        rig.model.sampler.refreshAll()
        #expect(rig.model.systemState == .normal)
    }

    @Test func advisorSettingsPersist() {
        let rig = Rig()
        #expect(rig.model.advisorNotify == false, "off by default")
        rig.model.advisorNotify = true
        rig.model.advisorLevel = 85
        #expect(rig.harness.settings.get(.advisorNotify))
        #expect(rig.harness.settings.get(.advisorLevel) == 85)
    }
}
