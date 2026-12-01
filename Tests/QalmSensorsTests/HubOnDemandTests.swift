import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// The on-demand reads (`refresh`, `reveal`, `record`), history capacity and element history.
@MainActor @Suite struct HubOnDemandTests {
    let log: MetricID = "system.powerLog"
    let quality: MetricID = "network.quality"
    let serial: MetricID = "system.serial"

    func onDemandProbe() -> OnDemandProbe {
        let probe = OnDemandProbe(descriptors: [
            descriptor(log, unit: .none, maxDemand: .event, history: false),
            descriptor(quality, unit: .none, maxDemand: .event, history: true),
        ]) { [] }
        probe.onDemandModes = [log: .load, quality: .recorded]
        probe.onDemandValues = { [.text("system.powerLog", "Sleep at 10:00")] }
        return probe
    }

    func waitFor(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func onDemandProbesAreNeverScheduledOrSnapshotted() async {
        let f = HubFixture()
        let probe = onDemandProbe()
        let hub = f.hub([ProbeFactory(OnDemandProbe.self) { _ in probe }])
        #expect(hub.onDemandRead(log) == .load)
        #expect(hub.onDemandRead(quality) == .recorded)
        let token = hub.subscribe([log, quality], demand: .fast) { _ in }
        #expect(hub.load.timers == 0)
        _ = await hub.snapshot(Set(MetricCategory.allCases))
        #expect(probe.samples == 0)
        #expect(probe.onDemandReads == 0)
        token.cancel()
    }

    @Test func refreshRunsTheLoadReadAndDeliversIt() async {
        let f = HubFixture()
        let probe = onDemandProbe()
        let hub = f.hub([ProbeFactory(OnDemandProbe.self) { _ in probe }])
        var delivered: [MetricReading] = []
        let token = hub.subscribe([log], demand: .event) { delivered += $0 }
        let got = await hub.refresh([log])
        #expect(got.map(\.value.text) == ["Sleep at 10:00"])
        #expect(hub.latest(log)?.value.text == "Sleep at 10:00")
        #expect(delivered.map(\.id) == [log])
        #expect(probe.onDemandReads == 1)
        #expect(hub.load.timers == 0)
        token.cancel()
    }

    @Test func refreshIgnoresMinimumIntervalForScheduledProbes() async {
        let f = HubFixture()
        var n = 0.0
        let probe = PublicProbe(descriptors: [descriptor("cpu.load.total")]) { n += 1; return [.number("cpu.load.total", n)] }
        probe.minInterval = 3_600
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in probe }])
        _ = await hub.snapshot([.compute])
        _ = await hub.snapshot([.compute])
        #expect(probe.samples == 1)                      // the interval holds for snapshots
        let got = await hub.refresh(["cpu.load.total"])
        #expect(probe.samples == 2)
        #expect(got.first?.value.number == 2)
    }

    @Test func recordAcceptsOnlyRecordedMetrics() {
        let f = HubFixture()
        let probe = onDemandProbe()
        let hub = f.hub([
            ProbeFactory(OnDemandProbe.self) { _ in probe },
            ProbeFactory(PublicProbe.self) { _ in makePublicProbe(["cpu.load.total"]) },
        ])
        var delivered: [MetricReading] = []
        let token = hub.subscribe([quality, "cpu.load.total"], demand: .passive) { delivered += $0 }
        hub.record([MetricReading(id: quality, value: .vector([412, 38, 1200, 18])),
                    MetricReading(id: "cpu.load.total", value: .number(99)),
                    MetricReading(id: log, value: .text("forged"))])
        #expect(delivered.map(\.id) == [quality])
        #expect(hub.latest(quality)?.value == .vector([412, 38, 1200, 18]))
        #expect(hub.latest("cpu.load.total")?.value.number != 99)
        #expect(hub.latest(log) == nil)
        #expect(hub.history(quality, element: 1).map(\.value) == [38])
        token.cancel()
    }

    @Test func revealReturnsTheValueAndKeepsNothing() async {
        final class SerialProbe: ScriptedProbe, @unchecked Sendable {
            override class var id: String { "test.serial" }
            override class var isUndocumented: Bool { true }
            override class var metricIDs: [MetricID] { ["system.serial"] }
        }
        let f = HubFixture()
        let probe = SerialProbe(descriptors: [descriptor(serial, unit: .none, maxDemand: .event,
                                                         source: .undocumentedKey("test"), history: false)]) {
            [.text("system.serial", "•••")]
        }
        probe.onDemandModes = [serial: .reveal]
        probe.revealed = [serial: .text("system.serial", "C02XYZ")]
        let hub = f.hub([ProbeFactory(SerialProbe.self) { _ in probe }])
        var delivered: [MetricReading] = []
        let token = hub.subscribe([serial], demand: .event) { delivered += $0 }
        await waitFor { hub.latest(serial) != nil }
        let shown = await hub.reveal(serial)
        #expect(shown?.value.text == "C02XYZ")
        #expect(hub.latest(serial)?.value.text == "•••")
        #expect(!delivered.contains { $0.value.text == "C02XYZ" })
        #expect(await hub.reveal("cpu.load.total") == nil)
        token.cancel()
    }

    @Test func historyCapacityFollowsTheDescriptor() {
        let f = HubFixture()
        let hub = f.hub([
            ProbeFactory(PublicProbe.self) { _ in
                PublicProbe(descriptors: [descriptor("cpu.load.total", maxDemand: .fast),
                                          descriptor("memory.used", maxDemand: .live),
                                          descriptor("network.vpn", maxDemand: .event, history: false)]) { [] }
            },
        ])
        #expect(hub.historyCapacity("cpu.load.total") == MetricHistory.fastSlots)
        #expect(hub.historyCapacity("memory.used") == MetricHistory.slots)
        #expect(hub.historyCapacity("network.vpn") == 0)
        #expect(hub.historyCapacity("not.there") == 0)
    }
}
