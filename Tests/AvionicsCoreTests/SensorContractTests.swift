import Foundation
import Testing
@testable import AvionicsCore

@Suite struct MetricTaxonomyTests {
    @Test func leafIDsAreUnique() {
        let ids = MetricTaxonomy.leaves.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func totalsMatchTheCoverageTable() {
        let leaves = MetricTaxonomy.leaves
        #expect(leaves.count == 239)
        #expect(leaves.filter { $0.status == .verified }.count == 203)
        #expect(leaves.filter { $0.status == .unverified }.count == 26)
        #expect(leaves.filter { $0.status == .notAvailable }.count == 10)
    }

    /// Spec 0A "Coverage": leaves per category, and V / U / N per category.
    @Test func perCategoryCountsMatchTheCoverageTable() {
        let expected: [MetricCategory: (total: Int, v: Int, u: Int, n: Int)] = [
            .power: (35, 30, 2, 3), .thermal: (15, 14, 0, 1), .compute: (29, 28, 1, 0), .memory: (13, 13, 0, 0),
            .storage: (22, 21, 0, 1), .display: (27, 21, 4, 2), .audioCapture: (21, 20, 1, 0), .input: (8, 6, 2, 0),
            .connectivity: (29, 21, 5, 3), .peripherals: (8, 4, 4, 0), .system: (23, 20, 3, 0), .security: (9, 5, 4, 0),
        ]
        for category in MetricCategory.allCases {
            let leaves = MetricTaxonomy.leaves(in: category)
            let e = expected[category]!
            #expect(leaves.count == e.total, "\(category)")
            #expect(leaves.filter { $0.status == .verified }.count == e.v, "\(category)")
            #expect(leaves.filter { $0.status == .unverified }.count == e.u, "\(category)")
            #expect(leaves.filter { $0.status == .notAvailable }.count == e.n, "\(category)")
        }
    }

    @Test func everyCategoryHasAPageCodeAndTitle() {
        let codes = MetricCategory.allCases.map(\.pageCode)
        #expect(Set(codes).count == 12)
        #expect(MetricCategory.power.pageCode == "ELEC")
        #expect(MetricCategory.allCases.allSatisfy { !$0.title.isEmpty })
    }

    @Test func idsLookLikeDomainDotName() {
        for leaf in MetricTaxonomy.leaves {
            #expect(leaf.id.rawValue.contains("."), "\(leaf.id)")
            #expect(!leaf.id.rawValue.contains(" "), "\(leaf.id)")
        }
    }

    @Test func lookup() {
        #expect(MetricTaxonomy.leaf("battery.power")?.category == .power)
        #expect(MetricTaxonomy.leaf("thermal.battery")?.category == .thermal)   // battery temperature lives in Thermal
        #expect(MetricTaxonomy.leaf("wifi.ssid")?.category == .connectivity)
        #expect(MetricTaxonomy.leaf("thermal.fan")?.status == .notAvailable)
        #expect(!MetricTaxonomy.contains("nope.nothing"))
    }
}

@Suite struct MetricTypeTests {
    @Test func demandOrderAndTimers() {
        #expect(SampleDemand.passive < .event)
        #expect(SampleDemand.event < .slow && SampleDemand.ambient < .live && SampleDemand.live < .fast)
        #expect(!SampleDemand.passive.isTimed && !SampleDemand.event.isTimed)
        #expect(SampleDemand.slow.isTimed && SampleDemand.fast.isTimed)
    }

    @Test func sourceIsUndocumented() {
        #expect(MetricSource.undocumentedKey("x").isUndocumented)
        #expect(MetricSource.privateFramework("x").isUndocumented)
        #expect(!MetricSource.publicAPI("x").isUndocumented)
        #expect(!MetricSource.commandLine("x").isUndocumented)
        #expect(!MetricSource.derived("x").isUndocumented)
    }

    @Test func unitSymbols() {
        #expect(MetricUnit.celsius.symbol == "°C")
        #expect(MetricUnit.watts.symbol == "W")
        #expect(MetricUnit.dBm.symbol == "dBm")
        #expect(MetricUnit.custom("rpm").symbol == "rpm")
        #expect(MetricUnit.none.symbol.isEmpty)
    }

    @Test func stateFromThresholds() {
        let d = FakeSensorHub.descriptor("thermal.soc.max", unit: .celsius, warnAbove: 85, criticalAbove: 100)
        #expect(d.state(for: 40) == .normal)
        #expect(d.state(for: 85) == .caution)
        #expect(d.state(for: 101) == .warning)
        let battery = FakeSensorHub.descriptor("battery.percent", unit: .percent, warnBelow: 20, criticalBelow: 10)
        #expect(battery.state(for: 50) == .normal)
        #expect(battery.state(for: 15) == .caution)
        #expect(battery.state(for: 5) == .warning)
        #expect(MetricState.warning.word == "WARNING")
    }

    @Test func metricIDCodesAsAString() throws {
        let data = try JSONEncoder().encode(["leaf": MetricID("power.source")])
        #expect(String(decoding: data, as: UTF8.self) == #"{"leaf":"power.source"}"#)
        let back = try JSONDecoder().decode([String: MetricID].self, from: data)
        #expect(back["leaf"] == "power.source")
    }
}

@MainActor @Suite struct FakeSensorHubTests {
    @Test func deliversOnlySubscribedIDsInOneBatch() {
        let hub = FakeSensorHub(catalog: [FakeSensorHub.descriptor("battery.percent", unit: .percent)])
        var batches: [[MetricReading]] = []
        let token = hub.subscribe(["battery.percent"], demand: .event) { batches.append($0) }
        hub.publish([MetricReading(id: "battery.percent", value: .number(80)),
                     MetricReading(id: "cpu.load.total", value: .number(12))])
        #expect(batches.count == 1)
        #expect(batches.first?.map(\.id) == ["battery.percent"])
        token.cancel()
        hub.publish("battery.percent", .number(79))
        #expect(batches.count == 1)
        #expect(hub.latest("battery.percent")?.value == .number(79))
        #expect(hub.history("battery.percent").map(\.value) == [80, 79])
    }

    @Test func passiveSubscribersReceiveButStartNoTimer() {
        let hub = FakeSensorHub(catalog: [FakeSensorHub.descriptor("storage.available", unit: .bytes, maxDemand: .slow)])
        var received = 0
        let passive = hub.subscribe(["storage.available"], demand: .passive) { _ in received += 1 }
        #expect(hub.load.timedTiers.isEmpty)
        hub.publish("storage.available", .number(1e9))
        #expect(received == 1)
        let ambient = hub.subscribe(["storage.available"], demand: .fast) { _ in }
        #expect(hub.activeDemand(for: "storage.available") == .slow)   // capped by maxDemand
        #expect(hub.load.timedTiers == [.slow])
        ambient.cancel()
        #expect(hub.load.timedTiers.isEmpty)
        _ = passive
    }

    @Test func catalogObserversAndSnapshot() async {
        let hub = FakeSensorHub()
        var changes = 0
        let token = hub.observeCatalog { changes += 1 }
        hub.catalog = [FakeSensorHub.descriptor("battery.power", unit: .watts),
                       FakeSensorHub.descriptor("memory.used", unit: .bytes)]
        #expect(changes == 1)
        hub.publish("battery.power", .number(-7.1))
        hub.publish("memory.used", .number(8e9))
        let power = await hub.snapshot([.power])
        #expect(power.map(\.id) == ["battery.power"])
        #expect(hub.snapshotCount == 1)
        _ = token
    }

    @Test func forceStreamOnlyWhileTokenLives() {
        let force = FakeTrackpadForce()
        var frames = 0
        var token: ObservationToken? = force.start { _ in frames += 1 }
        force.emit(ForceFrame(grams: 12, normalized: 0.1, contacts: 1, timestamp: 0))
        #expect(frames == 1 && force.subscriberCount == 1)
        token = nil
        force.emit(ForceFrame(grams: 12, normalized: 0.1, contacts: 1, timestamp: 1))
        #expect(frames == 1 && force.subscriberCount == 0)
        _ = token
        let off = FakeTrackpadForce(isAvailable: false)
        _ = off.start { _ in frames += 1 }
        #expect(off.subscriberCount == 0)
    }

    @Test func noSensorsIsEmpty() async {
        let hub = NoSensors()
        #expect(hub.catalog.isEmpty)
        #expect(await hub.snapshot(Set(MetricCategory.allCases)).isEmpty)
        #expect(hub.load == .idle)
        #expect(!NoTrackpadForce().isAvailable)
    }
}
