import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmSensors

/// A command-line probe: 3 s budget, no listeners, so it is read on the slow lane.
final class SlowCLIProbe: ScriptedProbe, @unchecked Sendable {
    override class var id: String { "test.slowCLI" }
    override class var metricIDs: [MetricID] { ["security.sip"] }
}

/// An executor that holds work until the test runs it, so "still out" can be observed.
final class HeldExecutor: SensorExecutor, @unchecked Sendable {
    private let pending = Mutex<[@Sendable () -> Void]>([])
    var count: Int { pending.withLock { $0.count } }
    func run(_ work: @escaping @Sendable () -> Void) { pending.withLock { $0.append(work) } }
    /// Runs everything held so far (and anything it adds) on the caller.
    func drain() {
        while let next = pending.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { next() }
    }
}

@MainActor @Suite struct HubSlowLaneTests {
    let fastID: MetricID = "cpu.load.total"
    let slowID: MetricID = "security.sip"

    func probes() -> (fast: PublicProbe, slow: SlowCLIProbe) {
        let fast = PublicProbe(descriptors: [descriptor(fastID)]) { [.number("cpu.load.total", 12)] }
        let slow = SlowCLIProbe(descriptors: [descriptor(slowID, unit: .none, maxDemand: .slow)]) {
            [.flag("security.sip", true)]
        }
        slow.budgetValue = 3
        return (fast, slow)
    }

    @Test func laneRule() {
        let (fast, slow) = probes()
        #expect(!SensorEngine.isSlowLane(fast))
        #expect(SensorEngine.isSlowLane(slow))
        slow.events = true   // a probe with listeners stays on the probe lane
        #expect(!SensorEngine.isSlowLane(slow))
        slow.events = false
        slow.budgetValue = SensorEngine.slowLaneBudget
        #expect(!SensorEngine.isSlowLane(slow))
    }

    /// Budget: with a 2.5 s command-line probe due, the hub's queue spends no time on it; the
    /// fast probe's value is delivered before the slow read even starts.
    @Test func primeDeliversFastValuesWhileTheSlowReadIsOut() {
        let f = HubFixture()
        let lane = HeldExecutor()
        let (fast, slow) = probes()
        slow.slowRead = { f.clock.advance(2.5) }   // what `system_profiler` costs on a busy Mac
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in fast },
                         ProbeFactory(SlowCLIProbe.self) { _ in slow }], slowLane: lane)
        var delivered: [MetricID] = []
        let before = f.clock.now
        let token = hub.subscribe([fastID, slowID], demand: .slow) { delivered += $0.map(\.id) }
        #expect(f.clock.now - before == 0)       // hub-queue time spent on the slow probe: none
        #expect(delivered == [fastID])           // the fast probe did not wait
        #expect(slow.samples == 0)
        #expect(lane.count == 1)
        lane.drain()
        #expect(slow.samples == 1)
        #expect(delivered == [fastID, slowID])
        #expect(hub.latest(slowID)?.value == .flag(true))
        token.cancel()
    }

    @Test func aSlowProbeIsNeverReadTwiceAtOnce() {
        let f = HubFixture()
        let lane = HeldExecutor()
        let (fast, slow) = probes()
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in fast },
                         ProbeFactory(SlowCLIProbe.self) { _ in slow }], slowLane: lane)
        let token = hub.subscribe([slowID], demand: .slow) { _ in }
        let interval = f.timers.live.first?.interval ?? 0
        f.timers.fire(interval: interval)
        f.timers.fire(interval: interval)
        #expect(lane.count == 1)                 // the prime read is still out
        lane.drain()
        #expect(slow.samples == 1)
        f.timers.fire(interval: interval)
        lane.drain()
        #expect(slow.samples == 2)
        token.cancel()
    }

    @Test func snapshotWaitsForSlowReadsWithoutHoldingTheHubQueue() async {
        let f = HubFixture()
        let lane = HeldExecutor()
        let (fast, slow) = probes()
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in fast },
                         ProbeFactory(SlowCLIProbe.self) { _ in slow }], slowLane: lane)
        let drainer = Task { @MainActor in
            while lane.count == 0 { await Task.yield() }
            #expect(fast.samples == 1)           // the fast read finished before the slow one ran
            lane.drain()
        }
        let got = await hub.snapshot([.compute, .security])
        await drainer.value
        #expect(Set(got.map(\.id)) == [fastID, slowID])
        #expect(slow.samples == 1)
    }

    @Test func slowOverrunsStillDemote() {
        let f = HubFixture()
        let (fast, slow) = probes()
        _ = fast
        slow.slowRead = { f.clock.advance(4) }   // over the 3 s budget every time
        // Through the engine: hand out, read, take back, three times.
        let direct = SensorEngine(clock: f.clock.closure)
        _ = direct.discover([ProbeFactory(SlowCLIProbe.self) { _ in slow }], options: SensorOptions(), quarantine: nil)
        var demoted: [String: Int] = [:]
        for _ in 0..<SensorEngine.overrunLimit {
            let reads = direct.beginReads([SlowCLIProbe.id], fresh: true)
            #expect(reads.count == 1)
            #expect(reads.first?.isSlow == true)
            let (raw, elapsed) = reads[0].read()
            let done = direct.finish(reads[0], raw: raw, elapsed: elapsed)
            #expect(done?.readings.map(\.id) == [slowID])
            demoted.merge(done?.demoted ?? [:]) { $1 }
        }
        #expect(demoted[SlowCLIProbe.id] == 1)
    }

    @Test func aReadFromBeforeARebuildIsDropped() {
        let f = HubFixture()
        let (_, slow) = probes()
        let engine = SensorEngine(clock: f.clock.closure)
        _ = engine.discover([ProbeFactory(SlowCLIProbe.self) { _ in slow }], options: SensorOptions(), quarantine: nil)
        let reads = engine.beginReads([SlowCLIProbe.id])
        #expect(reads.count == 1)
        engine.shutDown()
        let (raw, elapsed) = reads[0].read()
        #expect(engine.finish(reads[0], raw: raw, elapsed: elapsed)?.readings.isEmpty == true)
    }
}
