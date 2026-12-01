import Foundation
import QalmCore
import Testing
@testable import QalmTelemetry

/// Spec 7.5 and 7.7 item 5: the schema, identifiers off by default, round trip, a Markdown table.
@MainActor @Suite struct SnapshotTests {
    let takenAt = Date(timeIntervalSince1970: 1_796_133_771)   // 2026-12-01T14:02:51Z

    func hub() -> FakeSensorHub {
        let hub = FakeSensorHub(catalog: Catalog.small)
        hub.publish("battery.power", .number(21.56), date: takenAt.addingTimeInterval(-0.4))
        hub.publish("battery.percent", .number(82), date: takenAt)
        hub.publish("cpu.load.perCore", .vector([10, 20, 30]), date: takenAt)
        hub.publish("system.serial", .text("F2L123456"), date: takenAt)
        hub.publish("system.model", .text("Mac16,12"), date: takenAt)
        hub.publish("system.chip", .text("Apple M4"), date: takenAt)
        hub.publish("network.vpn", .flag(true), date: takenAt)
        return hub
    }

    func result(_ options: SnapshotOptions, hub: FakeSensorHub? = nil) async -> SnapshotResult {
        let hub = hub ?? self.hub()
        let readings = await hub.snapshot(Set(MetricCategory.allCases))
        return SnapshotBuilder.build(readings: readings, hub: hub, options: options, takenAt: takenAt)
    }

    @Test func identifiersAreExcludedByDefault() async throws {
        let r = await result(SnapshotOptions())
        #expect(!r.document.metrics.contains { $0.id == "system.serial" })
        let json = try SnapshotRenderer.json(r.document)
        #expect(!json.contains("F2L123456"))
        #expect(!SnapshotRenderer.markdown(r).contains("F2L123456"))
    }

    /// `read_telemetry` encodes with `SnapshotEncoder.document` (no identifiers, no history): the
    /// export with the default options must produce the very same text.
    @Test func exportJSONIsWhatCoresEncoderProduces() async throws {
        let hub = hub()
        let readings = await hub.snapshot(Set(MetricCategory.allCases))
        let export = try SnapshotRenderer.json(
            SnapshotBuilder.build(readings: readings, hub: hub, options: SnapshotOptions(), takenAt: takenAt).document)
        let core = try SnapshotEncoder.json(
            SnapshotEncoder.document(readings: readings, descriptor: { hub.descriptor($0) }, includeIdentifiers: false,
                                     takenAt: takenAt))
        #expect(export == core)
        #expect(!export.contains("truncated") && !export.contains("\"note\""))
    }

    @Test func identifiersAreIncludedWhenAsked() async {
        let r = await result(SnapshotOptions(includeIdentifiers: true))
        #expect(r.document.metrics.contains { $0.id == "system.serial" })
    }

    @Test func documentMatchesTheSchemaAndRoundTrips() async throws {
        let r = await result(SnapshotOptions())
        #expect(r.document.schema == "qalm.snapshot/1")
        #expect(r.document.takenAt == "2026-12-01T14:02:51Z")
        #expect(r.document.host.model == "Mac16,12")
        #expect(r.document.host.chip == "Apple M4")
        let json = try SnapshotRenderer.json(r.document)
        let decoded = try JSONDecoder().decode(SnapshotDocument.self, from: Data(json.utf8))
        #expect(decoded == r.document)
        let power = try #require(decoded.metrics.first { $0.id == "battery.power" })
        #expect(power.title == "battery.power")
        #expect(power.category == "power")
        #expect(power.value == .number(21.56))
        #expect(power.unit == "W")
        #expect(power.state == "normal")
        #expect(power.quality == "measured")
        #expect(power.source.class == "U")
        #expect(power.source.detail == "AppleSmartBattery PowerTelemetryData.BatteryPower")
        #expect(power.sampledAt == "2026-12-01T14:02:50.600Z")
        #expect(power.history == nil)
    }

    @Test func valueKindsEncodeNaturally() async throws {
        let r = await result(SnapshotOptions())
        let json = try SnapshotRenderer.json(r.document)
        let object = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let metrics = try #require(object["metrics"] as? [[String: Any]])
        let byID = Dictionary(uniqueKeysWithValues: metrics.compactMap { m in (m["id"] as? String).map { ($0, m) } })
        #expect(byID["cpu.load.perCore"]?["value"] as? [Double] == [10, 20, 30])
        #expect(byID["network.vpn"]?["value"] as? Bool == true)
        #expect(byID["system.chip"]?["value"] as? String == "Apple M4")
        #expect(byID["battery.percent"]?["state"] as? String == "normal")
    }

    @Test func historyIsOptionalAndTenMinutes() async throws {
        let hub = hub()
        hub.setHistory("battery.power", (0..<900).map { MetricSample(date: takenAt.addingTimeInterval(Double($0 - 899)), value: Double($0)) })
        let without = await result(SnapshotOptions(), hub: hub)
        #expect(without.document.metrics.allSatisfy { $0.history == nil })
        let with = await result(SnapshotOptions(includeHistory: true), hub: hub)
        let power = try #require(with.document.metrics.first { $0.id == "battery.power" }?.history)
        #expect(power.stepSeconds == 1)
        #expect(power.values.count == 601, "ten minutes at 1 Hz, both ends included")
        #expect(power.values.last == 899)
    }

    @Test func nonFiniteNumbersDoNotBreakJSON() async throws {
        let hub = FakeSensorHub(catalog: [Catalog.power])
        hub.publish("battery.power", .number(.nan), date: takenAt)
        let r = await result(SnapshotOptions(), hub: hub)
        let json = try SnapshotRenderer.json(r.document)
        let decoded = try JSONDecoder().decode(SnapshotDocument.self, from: Data(json.utf8))
        #expect(decoded.metrics.first?.value == .text("n/a"))
    }

    @Test func notAvailableLeavesAreNeverExported() async {
        let fan = MetricDescriptor(id: "thermal.fan", category: .thermal, title: "Fan", shortLabel: "FAN", unit: .none,
                                   source: .publicAPI("x"), maxDemand: .live)
        let hub = FakeSensorHub(catalog: [fan])
        hub.publish("thermal.fan", .number(1))
        let r = await result(SnapshotOptions(), hub: hub)
        #expect(r.document.metrics.isEmpty)
    }

    @Test func markdownIsATablePerCategory() async {
        let r = await result(SnapshotOptions())
        let md = SnapshotRenderer.markdown(r)
        #expect(md.contains("## Battery & Power"))
        #expect(md.contains("## CPU & GPU"))
        #expect(md.contains("| Metric | Value | Unit | State | Source |"))
        #expect(md.contains("| --- | --- | --- | --- | --- |"))
        #expect(md.contains("| battery.power | +21.6 | W | NORMAL | U AppleSmartBattery PowerTelemetryData.BatteryPower |"))
        #expect(md.contains("| battery.percent | 82 | % | NORMAL | P Fake |"))
        #expect(md.contains("| cpu.load.perCore | 10, 20, 30 | % |"))
        let tableLines = md.split(separator: "\n").filter { $0.hasPrefix("|") }
        for line in tableLines {
            #expect(line.hasSuffix("|"))
        }
    }

    @Test func markdownEscapesPipesAndNewlines() {
        #expect(SnapshotRenderer.cell("a|b\nc") == "a\\|b c")
    }

    @Test func fileNameFollowsTheSpecPattern() {
        let utc = TimeZone(identifier: "UTC")!
        #expect(SnapshotRenderer.fileName(format: .json, date: takenAt, timeZone: utc) == "qalm-snapshot-20261201-140251.json")
        #expect(SnapshotRenderer.fileName(format: .markdown, date: takenAt, timeZone: utc) == "qalm-snapshot-20261201-140251.md")
    }

    @Test func serviceCallsSnapshotOncePerExportAndScopesCategories() async {
        let hub = hub()
        let service = SnapshotService(hub: hub, now: { takenAt })
        let page = await service.make(page: .category(.power), options: SnapshotOptions(scope: .currentPage))
        #expect(hub.snapshotCount == 1)
        #expect(Set(page.document.metrics.map(\.category)) == ["power"])
        let all = await service.make(page: .category(.power), options: SnapshotOptions(scope: .allPages))
        #expect(hub.snapshotCount == 2)
        #expect(Set(all.document.metrics.map(\.category)).count > 1)
    }

    @Test func overviewScopeCoversItsFiveCategories() async {
        let hub = hub()
        let service = SnapshotService(hub: hub, now: { takenAt })
        let result = await service.make(page: .overview, options: SnapshotOptions())
        let categories = Set(result.document.metrics.map(\.category))
        #expect(categories.isSubset(of: ["power", "thermal", "compute", "memory", "connectivity"]))
        #expect(!categories.contains("system"))
    }
}
