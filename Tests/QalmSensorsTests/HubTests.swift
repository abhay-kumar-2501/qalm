import Foundation
import QalmCore
import Testing
@testable import QalmSensors

func makePublicProbe(_ ids: [MetricID], maxDemand: SampleDemand = .fast, value: Double = 42) -> PublicProbe {
    PublicProbe(descriptors: ids.map { descriptor($0, maxDemand: maxDemand) }) {
        ids.map { MetricReading.number($0, value) }
    }
}

/// The scheduler, back-off, passive rule, gating, quarantine and range checks (spec 4.1 to 4.6),
/// on a fake clock with manual timers and inline execution.
@MainActor @Suite struct HubSchedulingTests {
    let cpu: MetricID = "cpu.load.total"
    let mem: MetricID = "memory.used"


    @Test func noSubscribersMeansNoTimers() {
        let f = HubFixture()
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in makePublicProbe([MetricID("cpu.load.total")]) }])
        #expect(hub.catalog.map(\.id) == [cpu])
        #expect(hub.load.timers == 0)
        #expect(hub.load.timedTiers.isEmpty)
        #expect(f.timers.live.isEmpty)
    }

    @Test func backgroundHistoryRunsOneAmbientTimerOnly() {
        let f = HubFixture(backgroundHistory: true)
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in makePublicProbe([MetricID("cpu.load.total"), "network.vpn"]) }])
        #expect(hub.load.timedTiers == [.ambient])
        #expect(hub.timerIntervals == [.ambient: 5])
        f.settings.set(SettingKey<Bool>.telemetryKeepHistory, false)
        #expect(hub.load.timers == 0)
    }

    @Test func dashboardStartsAndStopsLiveAndFastTimers() {
        let f = HubFixture()
        let hub = f.hub([
            ProbeFactory(PublicProbe.self) { _ in makePublicProbe([MetricID("cpu.load.total")]) },
            ProbeFactory(UndocumentedProbe.self) { _ in
                UndocumentedProbe(descriptors: [descriptor(MetricID("memory.used"), unit: .bytes, maxDemand: .live)]) { [.number(MetricID("memory.used"), 1)] }
            },
        ])
        let fast = hub.subscribe([cpu], demand: .fast) { _ in }
        let live = hub.subscribe([mem], demand: .fast) { _ in }   // capped by maxDemand .live
        #expect(hub.timerIntervals == [.fast: 0.25, .live: 1])
        fast.cancel()
        live.cancel()
        #expect(hub.load.timers == 0)
        #expect(f.timers.live.isEmpty)
    }

    @Test func ratesFollowPowerConditions() {
        let f = HubFixture()
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in makePublicProbe([MetricID("cpu.load.total")]) }])
        let token = hub.subscribe([cpu], demand: .fast) { _ in }
        #expect(hub.timerIntervals[.fast] == 0.25)
        f.power.source = .battery
        #expect(hub.timerIntervals[.fast] == 0.5)          // 2 Hz on battery
        f.power.isLowPowerMode = true
        #expect(hub.timerIntervals[.fast] == 2)            // nothing above 0.5 Hz
        f.power.isLowPowerMode = false
        f.power.thermalState = .serious
        #expect(hub.timerIntervals[.fast] == 1)            // halved at .serious
        f.power.isScreenAsleepOrLocked = true
        #expect(hub.load.timers == 0)                      // nothing fires while locked
        f.power.isScreenAsleepOrLocked = false
        #expect(hub.load.timers == 1)
        _ = token
    }

    @Test func leewayIsTenOrTwentyPercent() {
        let f = HubFixture()
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in makePublicProbe([MetricID("cpu.load.total")]) }])
        let a = hub.subscribe([cpu], demand: .ambient) { _ in }
        #expect(f.timers.live.first?.leeway == 1)          // 20% of 5 s
        a.cancel()
        let b = hub.subscribe([cpu], demand: .live) { _ in }
        #expect(f.timers.live.first.map { abs($0.leeway - 0.1) < 1e-9 } == true)
        _ = b
    }

    @Test func passiveReceivesOthersTicksButNeverStartsATimer() {
        let f = HubFixture()
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in makePublicProbe([MetricID("cpu.load.total")]) }])
        var passiveGot: [MetricReading] = []
        let passive = hub.subscribe([cpu], demand: .passive) { passiveGot += $0 }
        #expect(hub.load.timers == 0)
        #expect(passiveGot.isEmpty)                         // no prime read for passive
        let live = hub.subscribe([cpu], demand: .live) { _ in }
        let primed = passiveGot.count
        #expect(primed == 1)                                // the live subscriber's first read reaches it
        f.timers.fire(interval: 1)
        #expect(passiveGot.count == primed + 1)
        live.cancel()
        #expect(hub.load.timers == 0)
        _ = passive
    }

    @Test func eventListenersFollowSubscribersIncludingPassive() {
        let f = HubFixture()
        let probe = EventProbe(descriptors: [descriptor("power.source", unit: .none, maxDemand: .event)], events: true) {
            [.text("power.source", "AC")]
        }
        let hub = f.hub([ProbeFactory(EventProbe.self) { _ in probe }])
        var got: [MetricReading] = []
        let token = hub.subscribe(["power.source"], demand: .passive) { got += $0 }
        #expect(probe.eventStarts == 1)
        #expect(hub.load.timers == 0)
        probe.emit?([.text("power.source", "Battery")])
        #expect(got.last?.value == .text("Battery"))
        #expect(hub.latest("power.source")?.value == .text("Battery"))
        token.cancel()
        #expect(probe.eventStops == 1)
    }

    @Test func newSubscriberGetsAValueWithoutWaitingForATick() {
        let f = HubFixture()
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in makePublicProbe([MetricID("cpu.load.total")], value: 7) }])
        var got: [MetricReading] = []
        let token = hub.subscribe([cpu], demand: .ambient) { got += $0 }
        #expect(got.map(\.value) == [.number(7)])
        _ = token
    }

    @Test func undocumentedOffNeverConstructsThoseProbes() {
        let f = HubFixture(undocumented: false)
        let made = Counter()
        let hub = f.hub([
            ProbeFactory(PublicProbe.self) { _ in makePublicProbe([MetricID("cpu.load.total")]) },
            ProbeFactory(UndocumentedProbe.self) { _ in
                made.increment()
                return UndocumentedProbe(descriptors: [descriptor(MetricID("memory.used"))]) { [] }
            },
        ])
        #expect(made.count == 0)
        #expect(hub.catalog.map(\.id) == [cpu])
        #expect(!hub.catalog.contains { $0.source.isUndocumented })
        f.settings.set(SettingKey<Bool>.sensorsUndocumented, true)
        #expect(made.count == 1)
        #expect(hub.catalog.map(\.id).contains(mem))
        f.settings.set(SettingKey<Bool>.sensorsUndocumented, false)
        #expect(hub.catalog.map(\.id) == [cpu])           // removed at once
    }

    @Test func rangeCheckDropsImplausibleUndocumentedValues() {
        let f = HubFixture()
        let hub = f.hub([ProbeFactory(UndocumentedProbe.self) { _ in
            UndocumentedProbe(descriptors: [descriptor("thermal.soc.max", unit: .celsius,
                                                       source: .undocumentedKey("HID"))]) {
                [.number("thermal.soc.max", 900)]
            }
        }])
        var got: [MetricReading] = []
        let token = hub.subscribe(["thermal.soc.max"], demand: .live) { got += $0 }
        f.timers.fire(interval: 1)
        #expect(got.isEmpty)
        #expect(hub.latest("thermal.soc.max") == nil)
        _ = token
    }

    @Test func missingSymbolHidesTheProbe() {
        typealias Fn = @convention(c) () -> Int32
        #expect(PrivateSymbol.load(framework: PrivateSymbol.ioKit, symbol: "QalmNoSuchSymbol_\(UUID().uuidString.prefix(8))", as: Fn.self) == nil)
        #expect(PrivateSymbol.load(framework: "/System/Library/PrivateFrameworks/QalmMissing.framework/QalmMissing",
                                   symbol: "x", as: Fn.self) == nil)
        let f = HubFixture()
        let hub = f.hub([ProbeFactory(UndocumentedProbe.self) { _ in UndocumentedProbe(descriptors: []) { [] } }])
        #expect(hub.catalog.isEmpty)
    }

    @Test func threeOverrunsDemoteOneTier() {
        let f = HubFixture()
        let clock = f.clock
        let probe = makePublicProbe([cpu])
        probe.slowRead = { clock.advance(0.05) }           // 50 ms against a 20 ms budget
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in probe }])
        let token = hub.subscribe([cpu], demand: .fast) { _ in }   // prime read: overrun 1
        #expect(hub.timerIntervals[.fast] == 0.25)
        f.timers.fire(interval: 0.25)                               // 2
        f.timers.fire(interval: 0.25)                               // 3 -> demoted
        #expect(hub.timerIntervals[.fast] == nil)
        #expect(hub.timerIntervals[.live] == 1)
        _ = token
    }

    @Test func failedReadMarksValuesStale() {
        let f = HubFixture()
        var fail = false
        let probe = PublicProbe(descriptors: [descriptor(cpu)]) { fail ? [] : [.number("cpu.load.total", 5)] }
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in probe }])
        var got: [MetricReading] = []
        let token = hub.subscribe([cpu], demand: .live) { got += $0 }
        fail = true
        f.timers.fire(interval: 1)
        #expect(got.last?.quality == .stale)
        #expect(hub.latest(cpu)?.quality == .stale)
        _ = token
    }

    @Test func minimumIntervalReusesTheLastRead() {
        let f = HubFixture()
        let probe = makePublicProbe([cpu])
        probe.minInterval = 3600
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in probe }])
        let token = hub.subscribe([cpu], demand: .slow) { _ in }
        f.timers.fire(interval: 60)
        f.timers.fire(interval: 60)
        #expect(probe.samples == 1)
        _ = token
    }

    @Test func historyKeepsNumbersAndVectorElements() {
        let f = HubFixture()
        var n = 0.0
        let probe = PublicProbe(descriptors: [descriptor(cpu), descriptor("cpu.load.perCore")]) {
            n += 1
            return [.number("cpu.load.total", n), .vector("cpu.load.perCore", [n, n * 2])]
        }
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in probe }])
        let token = hub.subscribe([cpu, "cpu.load.perCore"], demand: .fast) { _ in }
        f.timers.fire(interval: 0.25)
        #expect(hub.history(cpu).map(\.value) == [1, 2])
        #expect(hub.history(HistoryStore.elementID("cpu.load.perCore", 1)).map(\.value) == [2, 4])
        _ = token
    }

    @Test func snapshotReadsEveryMetricOfTheCategories() async {
        let f = HubFixture()
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in makePublicProbe([MetricID("cpu.load.total"), MetricID("memory.used")]) }])
        let readings = await hub.snapshot([.memory])
        #expect(readings.map(\.id) == [mem])
        #expect(hub.load.timers == 0)
    }

    @Test func shutDownStopsEverything() {
        let f = HubFixture(backgroundHistory: true)
        let probe = EventProbe(descriptors: [descriptor("power.source", unit: .none, maxDemand: .event)], events: true) { [] }
        let hub = f.hub([ProbeFactory(EventProbe.self) { _ in probe },
                         ProbeFactory(PublicProbe.self) { _ in makePublicProbe([MetricID("cpu.load.total")]) }])
        let token = hub.subscribe(["power.source"], demand: .event) { _ in }
        #expect(hub.load.timers == 1)
        hub.shutDown()
        #expect(f.timers.live.isEmpty)
        #expect(probe.eventStops == 1)
        _ = token
    }
}

@MainActor @Suite struct QuarantineTests {
    @Test func inflightAtLaunchQuarantinesAndNotifies() throws {
        let f = HubFixture()
        let file = f.directory.appendingPathComponent(Quarantine.fileName)
        try #"{"test.undocumented": "inflight"}"#.write(to: file, atomically: true, encoding: .utf8)
        let made = Counter()
        let hub = f.hub([
            ProbeFactory(UndocumentedProbe.self) { _ in
                made.increment()
                return UndocumentedProbe(descriptors: [descriptor("memory.used")]) { [.number("memory.used", 1)] }
            },
            ProbeFactory(PublicProbe.self) { _ in
                PublicProbe(descriptors: [descriptor("cpu.load.total")]) { [] }
            },
        ])
        #expect(made.count == 0)
        #expect(hub.catalog.map(\.id) == ["cpu.load.total"])    // the rest is intact
        #expect(hub.consumeQuarantineNotice() == ["test.undocumented"])
        #expect(hub.consumeQuarantineNotice().isEmpty)          // once
        let saved = try String(contentsOf: file, encoding: .utf8)
        #expect(saved.contains("quarantined:25F84"))
        hub.retry("test.undocumented")
        #expect(made.count == 1)
        #expect(hub.catalog.map(\.id).contains("memory.used"))
        #expect(try String(contentsOf: file, encoding: .utf8).contains("ok:25F84"))
    }

    @Test func firstRunGoesThroughInflightThenOK() {
        let dir = temporaryDirectory()
        let q = Quarantine(directory: dir, build: "25F84")
        #expect(q.needsCheck("p"))
        q.markInflight("p")
        #expect(Quarantine(directory: temporaryDirectory(), build: "25F84").state("p") == nil)
        q.markOK("p")
        #expect(!q.needsCheck("p"))
        #expect(Quarantine(directory: dir, build: "25F85").needsCheck("p"))   // new build: checked again
    }

    @Test func quarantineLiftsWhenTheBuildChanges() throws {
        let dir = temporaryDirectory()
        try #"{"p": "quarantined:25F84"}"#.write(to: dir.appendingPathComponent(Quarantine.fileName),
                                                 atomically: true, encoding: .utf8)
        #expect(Quarantine(directory: dir, build: "25F84").isQuarantined("p"))
        #expect(!Quarantine(directory: dir, build: "25G10").isQuarantined("p"))
    }

    @Test func unknownMajorVersionRequiresASelfTest() {
        let f = HubFixture()
        let hub = f.hub([ProbeFactory(UndocumentedProbe.self) { _ in
            UndocumentedProbe(descriptors: [descriptor("thermal.gpu", unit: .celsius)]) { [.number("thermal.gpu", 500)] }
        }], osMajor: 27)
        #expect(hub.catalog.isEmpty)
        #expect(hub.consumeQuarantineNotice() == ["test.undocumented"])
    }

    @Test func sharedQuarantineIsCreatedOnce() {
        let made = Counter()
        let dir = temporaryDirectory()
        let shared = SharedQuarantine { made.increment(); return Quarantine(directory: dir, build: "b") }
        #expect(shared.get() === shared.get())
        #expect(made.count == 1)
    }
}

@Suite struct TierPolicyTests {
    @Test func intervals() {
        let ac = PowerConditions()
        #expect(TierPolicy.interval(.slow, ac) == 60)
        #expect(TierPolicy.interval(.ambient, ac) == 5)
        #expect(TierPolicy.interval(.ambient, PowerConditions(onBattery: true)) == 10)
        #expect(TierPolicy.interval(.ambient, PowerConditions(lowPowerMode: true)) == 30)
        #expect(TierPolicy.interval(.live, PowerConditions(lowPowerMode: true)) == 2)
        #expect(TierPolicy.interval(.event, ac) == nil)
        #expect(TierPolicy.interval(.passive, ac) == nil)
        #expect(TierPolicy.interval(.live, PowerConditions(screenOff: true)) == nil)
        for tier in SampleDemand.allCases {
            if let s = TierPolicy.interval(tier, PowerConditions(lowPowerMode: true)) { #expect(s >= 2) }
        }
    }

    @Test func effectiveDemand() {
        #expect(TierPolicy.effectiveDemand(subscriberDemands: [(.passive, .fast)]) == nil)
        #expect(TierPolicy.effectiveDemand(subscriberDemands: [(.fast, .live), (.ambient, .fast)]) == .live)
        #expect(TierPolicy.effectiveDemand(subscriberDemands: [(.fast, .fast)], demotions: 1) == .live)
        #expect(TierPolicy.effectiveDemand(subscriberDemands: [(.fast, .fast)], demotions: 9) == .slow)
        #expect(TierPolicy.effectiveDemand(subscriberDemands: [(.live, .event)]) == .event)
    }

    @Test func rangeCheck() {
        #expect(!RangeCheck.accepts(.number(900), unit: .celsius))
        #expect(!RangeCheck.accepts(.number(-25), unit: .celsius))
        #expect(RangeCheck.accepts(.number(41.2), unit: .celsius))
        #expect(!RangeCheck.accepts(.number(250), unit: .watts))
        #expect(!RangeCheck.accepts(.number(.nan), unit: .count))
        #expect(!RangeCheck.accepts(.vector([40, 400]), unit: .celsius))
        #expect(RangeCheck.accepts(.text("x"), unit: .celsius))
    }

    @Test func historyRingWrapsAndWindows() {
        var ring = HistoryRing(capacity: 3)
        for i in 1...5 { ring.append(Double(i), milliseconds: UInt32(i * 1000)) }
        #expect(ring.samples(since: 0).map(\.value) == [3, 4, 5])
        #expect(ring.samples(since: 4000).map(\.value) == [4, 5])
        #expect(ring.bytes == 24)
    }
}
