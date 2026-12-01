import Foundation
import QalmCore
import Testing
@testable import QalmTelemetry

/// Spec 7.6: subscribe only while visible; swap on page change; cover drops to ambient; close cancels all.
@MainActor @Suite struct SamplerTests {
    func makeSampler(_ hub: FakeSensorHub, now: Date = Date()) -> TelemetrySampler {
        TelemetrySampler(hub: { hub }, now: { now })
    }

    @Test func nothingIsSubscribedUntilShown() {
        let hub = FakeSensorHub(catalog: Catalog.small)
        _ = makeSampler(hub)
        #expect(hub.activeSubscriptions.isEmpty)
        #expect(hub.load.timedTiers.isEmpty)
    }

    @Test func showSubscribesLiveFastAndHeader() {
        let hub = FakeSensorHub(catalog: Catalog.small)
        let sampler = makeSampler(hub)
        sampler.show(visible: ["battery.power", "cpu.load.total"])
        let subs = hub.activeSubscriptions
        #expect(subs.contains { $0.ids == ["battery.power"] && $0.demand == .live })
        #expect(subs.contains { $0.ids == ["cpu.load.total"] && $0.demand == .fast })
        let header = subs.first { $0.ids.contains("system.model") }
        #expect(header?.demand == .live)
        #expect(hub.activeDemand(for: "cpu.load.total") == .fast)
        #expect(hub.load.timedTiers == [.live, .fast])
        #expect(sampler.demand(for: "battery.power") == .live)
        #expect(sampler.demand(for: "cpu.load.total") == .fast)
    }

    @Test func changingPageSwapsSubscriptionsInOneCall() {
        let hub = FakeSensorHub(catalog: Catalog.small)
        let sampler = makeSampler(hub)
        sampler.show(visible: ["battery.power"])
        sampler.show(visible: ["battery.percent"])
        let visible = hub.activeSubscriptions.flatMap(\.ids)
        #expect(visible.contains("battery.percent"))
        #expect(!visible.contains("battery.power"))
    }

    @Test func closeCancelsEveryTokenAtOnce() {
        let hub = FakeSensorHub(catalog: Catalog.small)
        let sampler = makeSampler(hub)
        sampler.show(visible: ["battery.power", "cpu.load.total"])
        #expect(!hub.activeSubscriptions.isEmpty)
        sampler.close()
        #expect(hub.activeSubscriptions.isEmpty)
        #expect(hub.load.timedTiers.isEmpty)
        #expect(!sampler.isOpen)
    }

    @Test func coveredDropsEverythingToAmbientAndUncoveringRestoresLive() {
        let hub = FakeSensorHub(catalog: Catalog.small)
        let sampler = makeSampler(hub)
        sampler.show(visible: ["battery.power", "cpu.load.total"])
        sampler.setCovered(true)
        #expect(hub.activeSubscriptions.allSatisfy { $0.demand == .ambient })
        #expect(hub.load.timedTiers == [.ambient])
        sampler.setCovered(false)
        #expect(hub.activeDemand(for: "battery.power") == .live)
        #expect(hub.activeDemand(for: "cpu.load.total") == .fast)
    }

    @Test func readingsReachTheModelsAndHistoryIsTenMinutes() {
        let hub = FakeSensorHub(catalog: Catalog.small)
        let t0 = Date()
        let old = MetricSample(date: t0.addingTimeInterval(-700), value: 1)
        let recent = MetricSample(date: t0.addingTimeInterval(-60), value: 2)
        hub.setHistory("battery.power", [old, recent])
        let sampler = makeSampler(hub, now: t0)
        sampler.show(visible: ["battery.power"])
        let model = sampler.model(for: "battery.power")
        #expect(model?.samples == [recent], "the sample older than ten minutes is trimmed")
        hub.publish([MetricReading(id: "battery.power", value: .number(21.56), date: t0)])
        #expect(model?.reading?.value.number == 21.56)
        #expect(model?.samples.last?.value == 21.56)
        #expect(model?.state == .normal)
    }

    @Test func frozenHoldsTheDisplayAndUnfreezingCatchesUp() {
        let hub = FakeSensorHub(catalog: Catalog.small)
        let sampler = makeSampler(hub)
        sampler.show(visible: ["battery.power"])
        hub.publish("battery.power", .number(1))
        let model = sampler.model(for: "battery.power")
        sampler.setFrozen(true)
        hub.publish("battery.power", .number(2))
        #expect(model?.reading?.value.number == 1, "the card holds still")
        #expect(!hub.activeSubscriptions.isEmpty, "sampling continues")
        sampler.setFrozen(false)
        #expect(model?.reading?.value.number == 2)
    }

    @Test func aMetricMissingFromTheCatalogueHasNoModel() {
        let hub = FakeSensorHub(catalog: Catalog.small)
        let sampler = makeSampler(hub)
        #expect(sampler.model(for: "memory.free") == nil)
    }

    @Test func modelStatesFollowDescriptorThresholds() {
        let hub = FakeSensorHub(catalog: Catalog.small)
        hub.publish("battery.percent", .number(8))
        let sampler = makeSampler(hub)
        #expect(sampler.model(for: "battery.percent")?.state == .warning)
        hub.publish("battery.percent", .number(15))
        sampler.refreshAll()
        #expect(sampler.model(for: "battery.percent")?.state == .caution)
    }
}
