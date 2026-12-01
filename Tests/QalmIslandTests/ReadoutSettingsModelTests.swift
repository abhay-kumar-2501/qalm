import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

@MainActor @Suite struct ReadoutSettingsModelTests {
    @Test func showsTheDefaultsUntilTheUserEdits() {
        let harness = ReadoutContextHarness()
        let model = ReadoutSettingsModel(context: harness.context)
        // The harness catalogue lacks nothing the defaults need except battery.isCharging (not needed).
        #expect(model.usesDefaults)
        #expect(model.fields.map(\.metric.rawValue) == ["power.systemLoad", "thermal.soc.max", "battery.percent"])
        #expect(model.canAdd)
    }

    @Test func editingStoresTheListAndResetClearsIt() {
        let harness = ReadoutContextHarness()
        let model = ReadoutSettingsModel(context: harness.context)
        model.add("cpu.load.total")
        #expect(!model.usesDefaults)
        #expect(harness.settings.get(.readoutPinnedFields).map(\.metric.rawValue)
                == ["power.systemLoad", "thermal.soc.max", "battery.percent", "cpu.load.total"])
        #expect(!model.canAdd)                                       // four is the maximum
        model.add("memory.pressure")
        #expect(model.fields.count == 4)
        model.move(at: 3, by: -3)
        #expect(model.fields.first?.metric == "cpu.load.total")
        model.setFormat(.shortLabel, at: 0)
        #expect(harness.settings.get(.readoutPinnedFields)[0].format == .shortLabel)
        model.remove(at: 0)
        #expect(model.fields.count == 3)
        model.resetToDefaults()
        #expect(model.usesDefaults)
        #expect(harness.settings.get(.readoutPinnedFields).isEmpty)
    }

    @Test func theLastFieldCannotBeRemoved() {
        let harness = ReadoutContextHarness()
        harness.settings.set(.readoutPinnedFields, [ReadoutPin(metric: "battery.percent")])
        let model = ReadoutSettingsModel(context: harness.context)
        model.remove(at: 0)
        #expect(model.fields.count == 1)   // an empty list would silently mean "defaults"
    }

    @Test func togglesWriteTheirKeys() {
        let harness = ReadoutContextHarness()
        let model = ReadoutSettingsModel(context: harness.context)
        model.setEnabled(false)
        model.setCompact(false)
        model.setColorByState(false)
        #expect(!harness.settings.get(.islandReadoutEnabled))
        #expect(!harness.settings.get(.readoutCompact))
        #expect(!harness.settings.get(.readoutColorByState))
        #expect(!model.enabled && !model.compact && !model.colorByState)
    }

    @Test func followsSettingChangesMadeElsewhere() {
        let harness = ReadoutContextHarness()
        let model = ReadoutSettingsModel(context: harness.context)
        harness.settings.set(.readoutPinnedFields, [ReadoutPin(metric: "cpu.load.total", format: .glyph)])
        #expect(model.fields == [ReadoutPin(metric: "cpu.load.total", format: .glyph)])
        harness.settings.set(.islandReadoutEnabled, false)
        #expect(!model.enabled)
    }

    @Test func emptyCatalogueMeansSensorsAreOff() {
        let harness = ReadoutContextHarness(catalog: [])
        let model = ReadoutSettingsModel(context: harness.context)
        #expect(model.sensorsOff)
        #expect(model.fields.isEmpty)
        #expect(model.addable.isEmpty)
        // The catalogue arriving later is picked up.
        harness.hub.catalog = Array(defaultDescriptors().values)
        #expect(!model.sensorsOff)
        #expect(model.fields.count == 3)
    }

    @Test func fallsBackToDocumentedDefaultsWhenUndocumentedSensorsAreOff() {
        var catalog = defaultDescriptors()
        catalog.removeValue(forKey: "thermal.soc.max")
        catalog.removeValue(forKey: "power.systemLoad")
        let model = ReadoutSettingsModel(context: ReadoutContextHarness(catalog: Array(catalog.values)).context)
        #expect(model.fields.map(\.metric.rawValue) == ["battery.percent", "cpu.load.total", "memory.pressure"])
    }

    @Test func addableListsOnlyNumericUnchosenMetricsByCategory() {
        var catalog = Array(defaultDescriptors().values)
        catalog.append(readoutDescriptor("system.name", unit: .none))        // no unit, no range: not numeric
        let harness = ReadoutContextHarness(catalog: catalog)
        harness.hub.publish("cpu.load.total", .number(12))
        harness.hub.publish("battery.isCharging", .flag(true))
        let model = ReadoutSettingsModel(context: harness.context)
        let ids = model.addable.flatMap(\.metrics).map(\.id.rawValue)
        #expect(!ids.contains("system.name"))
        #expect(!ids.contains("battery.percent"))          // already a default field
        #expect(ids.contains("cpu.load.total"))
        #expect(ids.contains("memory.pressure"))
    }

    // MARK: Cell styles and preview (telemetry spec 8.5)

    @Test func stylePickerOffersOnlyValidStylesAndStoresTheChoice() {
        let harness = ReadoutContextHarness(catalog: cellCatalog())
        let model = ReadoutSettingsModel(context: harness.context)
        #expect(model.validStyles(for: "battery.percent") == [.value, .ring, .bar, .trend])
        #expect(model.validStyles(for: "network.down") == [.value, .trend, .pair])
        #expect(model.validStyles(for: "no.such") == [.value])
        model.setStyle(.ring, for: "battery.percent")
        #expect(harness.settings.get(.readoutCellStyles) == ["battery.percent": "ring"])
        #expect(model.style(of: "battery.percent") == .ring)
        model.setStyle(.value, for: "battery.percent")
        #expect(harness.settings.get(.readoutCellStyles).isEmpty)
        // A stored style that is no longer valid is still listed, so the picker has a selection.
        harness.settings.set(.readoutCellStyles, ["network.down": "ring"])
        #expect(model.validStyles(for: "network.down").last == .ring)
    }

    @Test func resetClearsStylesToo() {
        let harness = ReadoutContextHarness(catalog: cellCatalog())
        let model = ReadoutSettingsModel(context: harness.context)
        model.setStyle(.ring, for: "battery.percent")
        model.add("cpu.load.total")
        model.resetToDefaults()
        #expect(harness.settings.get(.readoutCellStyles).isEmpty)
        #expect(model.usesDefaults)
    }

    @Test func previewIsLiveAndAddsNoDemand() {
        let harness = ReadoutContextHarness(catalog: cellCatalog())
        let model = ReadoutSettingsModel(context: harness.context)
        #expect(model.previewCells.count == 3)
        let before = model.previewCells
        harness.hub.publish("battery.percent", .number(64))
        #expect(model.previewCells != before)
        model.setStyle(.ring, for: "battery.percent")
        guard case .ring = model.previewCells[2].kind else { Issue.record("preview did not follow the style"); return }
        // The preview follows values passively: no timed tier.
        #expect(harness.hub.activeSubscriptions.allSatisfy { $0.demand == .passive })
        #expect(harness.hub.load.timedTiers.isEmpty)
    }

    @Test func dragReorderMovesFields() {
        let list = ["a", "b", "c", "d"].map { ReadoutPin(metric: MetricID($0)) }
        #expect(ReadoutFieldList.moving(fromOffsets: [3], toOffset: 0, in: list).map(\.metric.rawValue) == ["d", "a", "b", "c"])
        #expect(ReadoutFieldList.moving(fromOffsets: [0], toOffset: 4, in: list).map(\.metric.rawValue) == ["b", "c", "d", "a"])
        #expect(ReadoutFieldList.moving(fromOffsets: [1], toOffset: 3, in: list).map(\.metric.rawValue) == ["a", "c", "b", "d"])
        #expect(ReadoutFieldList.moving(fromOffsets: [9], toOffset: 0, in: list) == list)
        #expect(ReadoutPin.Format.allCases.map(\.title) == ["Symbol", "Short label", "None"])
    }

    @Test func sensorsOffOffersTheSensorsPane() {
        let harness = ReadoutContextHarness(catalog: [])
        let model = ReadoutSettingsModel(context: harness.context)
        model.openSensorsSettings()
        #expect(harness.navigator.settingsRequests == [.sensors])
    }
}

/// The readout's menu (spec 8.1): "Open Telemetry" goes through Core's dashboard route, not the
/// Settings pane.
@MainActor @Suite struct ReadoutMenuTests {
    @Test func openTelemetryUsesTheDashboardRoute() throws {
        let harness = ReadoutContextHarness()
        let readout = MenuBarReadoutController(context: harness.context)
        let menu = NSMenu()
        readout.menuNeedsUpdate(menu)
        let item = try #require(menu.items.first { $0.title.hasPrefix("Open Telemetry") })
        let action = try #require(item.action)
        _ = (item.target as AnyObject?)?.perform(action, with: item)
        #expect(harness.navigator.telemetryDashboardRequests == 1)
        #expect(harness.navigator.settingsRequests.isEmpty)
    }
}
