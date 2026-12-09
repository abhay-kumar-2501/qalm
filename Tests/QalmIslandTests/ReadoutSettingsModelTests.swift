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

    /// V9: the options under "Show the readout in the menu bar" are dimmed while it is off.
    @Test func theOptionsFollowTheReadoutSwitch() {
        let harness = ReadoutContextHarness()
        let model = ReadoutSettingsModel(context: harness.context)
        model.setEnabled(true)
        #expect(model.optionsEnabled)
        model.setEnabled(false)
        #expect(!model.optionsEnabled)
    }

    /// V7: the Island's expanded readout line leaves out what its battery face shows.
    @Test func theIslandTextWithoutBatteryLeavesOutTheBatteryFields() {
        let fields = ReadoutDefaults.fields(available: Set(defaultDescriptors().keys))
        let kept = MenuBarReadoutController.withoutBatteryFields(fields)
        #expect(!kept.contains { $0.metric == "battery.percent" || $0.metric == "power.systemLoad" })
        #expect(kept.map(\.metric) == fields.map(\.metric).filter { $0 == "thermal.soc.max" })
    }

    /// Nit: a readout menu row is the title, a tab and the value right-aligned at the tab stop.
    @Test func menuRowsAlignTheValueRight() throws {
        let row = MenuBarReadoutController.menuRow(title: "Battery", value: "68%")
        #expect(row.string == "Battery\t68%")
        let style = try #require(row.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.tabStops.first?.alignment == .right)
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
}

/// The readout's menu (spec 8.1): "Open Mac Stats" goes through Core's dashboard route, not the
/// Settings pane.
@MainActor @Suite struct ReadoutMenuTests {
    @Test func openTelemetryUsesTheDashboardRoute() throws {
        let harness = ReadoutContextHarness()
        let readout = MenuBarReadoutController(context: harness.context, host: .fake())
        let menu = NSMenu()
        readout.menuNeedsUpdate(menu)
        let item = try #require(menu.items.first { $0.title.hasPrefix("Open Mac Stats") })
        let action = try #require(item.action)
        _ = (item.target as AnyObject?)?.perform(action, with: item)
        #expect(harness.navigator.telemetryDashboardRequests == 1)
        #expect(harness.navigator.settingsRequests.isEmpty)
    }
}

/// E#4 and the American spelling rule: the readout section's own copy.
@Suite struct ReadoutSettingsCopyTests {
    @Test func copyIsPlainAndAmerican() {
        let all = [ReadoutSettingsCopy.header, ReadoutSettingsCopy.showToggle, ReadoutSettingsCopy.compactToggle,
                   ReadoutSettingsCopy.colorToggle, ReadoutSettingsCopy.sensorsOff, ReadoutSettingsCopy.footer]
        // Explanations live in the section footer, not in parentheses in the toggles.
        #expect(!all.contains { $0.contains("(") })
        #expect(!all.joined(separator: " ").lowercased().contains("colour"))
        #expect(ReadoutSettingsCopy.colorToggle.hasPrefix("Color by state"))
        // The header is a normal sentence-case title; the old inner header was drawn lowercase.
        #expect(ReadoutSettingsCopy.header == "Menu bar readout")
    }
}
