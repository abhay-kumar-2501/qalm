import Foundation
import QalmCore
import Testing
@testable import QalmTelemetry

@Suite struct MetricTableSortTests {
    func row(_ id: String, _ name: String, value: Double?, source: String = "P", age: Double? = 1) -> MetricTableRow {
        MetricTableRow(id: MetricID(id), name: name, value: value, valueText: value.map { "\($0)" } ?? "--",
                       source: source, age: age, state: .normal)
    }

    var rows: [MetricTableRow] {
        [row("a", "Battery power", value: 21.5, source: "U", age: 0.4),
         row("b", "CPU load", value: nil, source: "P", age: nil),
         row("c", "Adapter", value: -3, source: "X", age: 12),
         row("d", "Zone", value: 21.5, source: "P", age: 3)]
    }

    @Test func byName() {
        #expect(MetricTableContent.sorted(rows, by: .name, ascending: true).map(\.name) == ["Adapter", "Battery power", "CPU load", "Zone"])
        #expect(MetricTableContent.sorted(rows, by: .name, ascending: false).map(\.name) == ["Zone", "CPU load", "Battery power", "Adapter"])
    }

    @Test func byValueKeepsMissingLast() {
        #expect(MetricTableContent.sorted(rows, by: .value, ascending: true).map(\.id.rawValue) == ["c", "a", "d", "b"])
        #expect(MetricTableContent.sorted(rows, by: .value, ascending: false).map(\.id.rawValue) == ["a", "d", "c", "b"])
    }

    @Test func bySourceThenName() {
        #expect(MetricTableContent.sorted(rows, by: .source, ascending: true).map(\.id.rawValue) == ["b", "d", "a", "c"])
        #expect(MetricTableContent.sorted(rows, by: .source, ascending: false).map(\.id.rawValue) == ["c", "a", "b", "d"])
    }

    @Test func byAgeKeepsMissingLast() {
        #expect(MetricTableContent.sorted(rows, by: .age, ascending: true).map(\.id.rawValue) == ["a", "d", "c", "b"])
        #expect(MetricTableContent.sorted(rows, by: .age, ascending: false).map(\.id.rawValue) == ["c", "d", "a", "b"])
    }

    @Test func columnKeyPaths() {
        #expect(MetricTableContent.key(for: \MetricTableRow.name) == .name)
        #expect(MetricTableContent.key(for: \MetricTableRow.sortValue) == .value)
        #expect(MetricTableContent.key(for: \MetricTableRow.source) == .source)
        #expect(MetricTableContent.key(for: \MetricTableRow.sortAge) == .age)
        #expect(MetricTableContent.key(for: \MetricTableRow.valueText) == nil)
    }

    @Test func identifyingValuesAreMasked() {
        let reading = MetricReading(id: "system.serial", value: .text("C02XYZ"))
        #expect(MetricTableContent.valueText(reading, descriptor: Catalog.serial) == "••••")
        let r = MetricTableContent.row(Catalog.serial, reading: reading, age: 1)
        #expect(r.valueText == "••••")
        #expect(r.value == nil)
        #expect(!r.valueText.contains("C02"))
        // Masked even before any reading arrives.
        #expect(MetricTableContent.valueText(nil, descriptor: Catalog.serial) == "••••")
    }

    @Test func rowMapping() {
        let reading = MetricReading(id: "battery.percent", value: .number(8))
        let r = MetricTableContent.row(Catalog.percent, reading: reading, age: 2)
        #expect(r.value == 8)
        #expect(r.state == .warning)
        #expect(r.source == "P")
        #expect(MetricTableContent.row(Catalog.power, reading: nil, age: nil).valueText == "--")
        #expect(MetricTableContent.row(Catalog.power, reading: nil, age: nil).source == "U")
        let vector = MetricTableContent.row(Catalog.cores, reading: MetricReading(id: "cpu.load.perCore", value: .vector([1, 2])), age: 0)
        #expect(vector.value == nil)
    }
}

@MainActor @Suite struct ViewModeTests {
    @Test func persistsAndToggles() {
        let h = Harness(catalog: Catalog.small)
        let model = makeInspectorModel(h)
        #expect(model.viewMode == .instruments)
        model.toggleViewMode()
        #expect(model.viewMode == .table)
        #expect(h.settings.get(.telemetryViewMode) == .table)
        // A new dashboard opens in the stored mode.
        #expect(makeInspectorModel(h).viewMode == .table)
        model.toggleViewMode()
        #expect(h.settings.get(.telemetryViewMode) == .instruments)
    }

    @Test func showInTableKeepsTheSelection() {
        let h = Harness(catalog: Catalog.small)
        let model = makeInspectorModel(h)
        model.open()
        model.select(page: .category(.power))
        model.select("battery.power")
        model.showInTable()
        #expect(model.viewMode == .table)
        #expect(model.selection == "battery.power")
        model.shutDown()
    }

    @Test func navigateSwitchesPageAndSubscribes() {
        let h = Harness(catalog: Catalog.small)
        let model = makeInspectorModel(h)
        model.open()
        model.select(page: .category(.power))
        model.navigate(to: "cpu.load.total")
        #expect(model.page == .category(.compute))
        #expect(model.selection == "cpu.load.total")
        #expect(h.hub.activeDemand(for: "cpu.load.total") != nil)
        // Already on the page: only the selection moves.
        model.navigate(to: "cpu.load.perCore")
        #expect(model.page == .category(.compute))
        #expect(model.selection == "cpu.load.perCore")
        // Unknown metric: nothing changes.
        model.navigate(to: "made.up")
        #expect(model.selection == "cpu.load.perCore")
        model.shutDown()
    }

    @Test func navigateClearsAFilterThatHidesTheMetric() {
        let h = Harness(catalog: Catalog.small)
        let model = makeInspectorModel(h)
        model.open()
        model.setFilter("battery")
        model.navigate(to: "cpu.load.total")
        #expect(!model.isFiltering)
        #expect(model.selection == "cpu.load.total")
        model.shutDown()
    }

    @Test func showInInstruments() {
        let h = Harness(catalog: Catalog.small)
        let model = makeInspectorModel(h)
        model.open()
        model.viewMode = .table
        // The Overview lists battery percent, so the page stays; system.model is not on it.
        model.showInInstruments("battery.percent")
        #expect(model.viewMode == .instruments)
        #expect(model.selection == "battery.percent")
        #expect(model.page == .overview)
        model.viewMode = .table
        model.showInInstruments("system.model")
        #expect(model.viewMode == .instruments)
        #expect(model.selection == "system.model")
        #expect(model.page == .category(.system))
        #expect(model.reticleIDs.contains("system.model"))
        model.shutDown()
    }

    @Test func tableArrowsMoveOneRow() {
        let h = Harness(catalog: Catalog.small)
        let model = makeInspectorModel(h)
        model.open()
        model.select(page: .category(.power))
        model.columns = 3
        model.viewMode = .table
        let ids = model.reticleIDs
        #expect(ids.count >= 2)
        model.select(ids[0])
        model.moveReticle(.down)
        #expect(model.selection == ids[1])
        model.shutDown()
    }
}

/// A dashboard model over the test harness's fake hub.
@MainActor func makeInspectorModel(_ h: Harness, onBattery: Bool = false) -> TelemetryModel {
    let hub = h.hub
    let provider: @MainActor () -> any SensorHubProviding = { hub }
    return TelemetryModel(
        sampler: TelemetrySampler(hub: provider),
        network: NetworkTestModel(runner: FakeRunner(.hang), hub: provider, confirm: h.confirm, activities: h.activities),
        advisor: ChargeTracker(hub: provider, settings: h.settings, activities: h.activities, openBatterySettings: {}),
        settings: h.settings, pasteboard: RecordingPasteboard(), displayModes: FakeDisplayModes(),
        spec: { SpecCardData.build(hub: hub) },
        isOnBattery: { onBattery })
}
