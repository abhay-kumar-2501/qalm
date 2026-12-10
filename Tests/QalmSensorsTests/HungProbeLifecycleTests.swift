import CoreAudio
import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmSensors

// Review of finding 2: where a probe hung decides whether its listeners are still removed; a
// probe that hung is never made again this session; a lane parks only so many threads. Fakes
// and inline lanes only.

/// Runs work inline, except that limited calls listed in `hang` are given up on at once.
final class ScriptedHangLane: SensorExecutor, @unchecked Sendable {
    private let pending = Mutex(0)
    /// Gives up on the next `n` limited calls.
    func hangNext(_ n: Int = 1) { pending.withLock { $0 = n } }
    func run(_ work: @escaping @Sendable () -> Void) { work() }
    func run(limit: TimeInterval, _ work: @escaping @Sendable () -> Void, hung: @escaping @Sendable () -> Void) {
        let hang = pending.withLock { n -> Bool in
            guard n > 0 else { return false }
            n -= 1
            return true
        }
        hang ? hung() : work()
    }
}

@MainActor @Suite struct HungProbeLifecycleTests {
    func engine(_ lane: ScriptedHangLane = ScriptedHangLane()) -> SensorEngine {
        let inline = InlineExecutor()
        return SensorEngine(clock: FakeClock().closure,
                            lanes: SensorEngine.Lanes(hub: inline, probes: lane, slow: inline, discovery: inline))
    }

    func eventProbe() -> EventProbe {
        EventProbe(descriptors: [descriptor("audio.output.volume", maxDemand: .event)], events: true) {
            [.number("audio.output.volume", 1)]
        }
    }

    /// A probe that hung in `sample()` still has its listeners removed, once, on a rebuild.
    @Test func aProbeThatHungInARead_stillGetsStopEvents() {
        let probe = eventProbe()
        let engine = engine()
        _ = engine.discover([ProbeFactory(EventProbe.self) { _ in probe }], options: SensorOptions(), quarantine: nil)
        engine.startEvents(EventProbe.id) { _ in }
        #expect(probe.eventStarts == 1)
        let reads = engine.beginReads([EventProbe.id])
        #expect(reads.count == 1)
        _ = engine.abandon(reads[0])                       // the watchdog gave up on the read
        #expect(engine.hungProbes == [EventProbe.id])
        engine.shutDown()
        #expect(probe.eventStops == 1)                     // listeners did not leak
    }

    /// A probe that hung in `startEvents` is not called again, not even to stop.
    @Test func aProbeThatHungInStartEvents_isNotCalledAgain() {
        let probe = eventProbe()
        let lane = ScriptedHangLane()
        let engine = engine(lane)
        _ = engine.discover([ProbeFactory(EventProbe.self) { _ in probe }], options: SensorOptions(), quarantine: nil)
        lane.hangNext()
        engine.startEvents(EventProbe.id) { _ in }
        #expect(engine.hungProbes == [EventProbe.id])
        engine.shutDown()
        #expect(probe.eventStarts == 0 && probe.eventStops == 0)
    }

    /// A probe that hung is never constructed again this session, across rebuilds and
    /// rediscoveries, so an always-hanging probe can't park one more thread each time.
    @Test func aHungProbeIsNeverMadeAgainThisSession() {
        let made = Counter()
        let factory = ProbeFactory(EventProbe.self) { _ in
            made.increment()
            return EventProbe(descriptors: [descriptor("audio.output.volume")]) { [] }
        }
        let engine = engine()
        _ = engine.discover([factory], options: SensorOptions(), quarantine: nil)
        let reads = engine.beginReads([EventProbe.id])
        _ = engine.abandon(reads[0])
        #expect(made.count == 1)
        for _ in 0..<3 {                                    // rebuilds
            engine.shutDown()
            let again = engine.discover([factory], options: SensorOptions(), quarantine: nil)
            #expect(again.hung == [EventProbe.id])
            #expect(again.descriptors.isEmpty)
        }
        let box = Mutex<SensorEngine.Discovery?>(nil)        // a rediscovery
        engine.rediscover([factory], options: SensorOptions(), quarantine: nil) { d in box.withLock { $0 = d } }
        #expect(box.withLock { $0?.hung } == [EventProbe.id])
        #expect(made.count == 1)
        #expect(engine.beginReads([EventProbe.id]).isEmpty)
    }

    /// The hub keeps reporting it after a rebuild and a rediscovery.
    @Test func theHubKeepsAHungProbeAcrossRebuilds() async {
        let lane = ScriptedHangLane()
        let f = HubFixture()
        let made = Counter()
        let hub = LiveSensorHub(power: f.power, settings: f.settings, log: Log(),
                                factories: [ProbeFactory(PublicProbe.self) { _ in
                                    made.increment()
                                    return PublicProbe(descriptors: [descriptor("memory.used", unit: .bytes)]) {
                                        [.number("memory.used", 1)]
                                    }
                                }],
                                executor: InlineExecutor(), probeLane: lane, timers: f.timers,
                                quarantine: { [directory = f.directory] in Quarantine(directory: directory, build: "25F84") },
                                clock: f.clock.closure, osMajor: 26, force: NoTrackpadForce())
        defer { hub.shutDown() }
        #expect(hub.descriptor("memory.used") != nil)
        lane.hangNext()
        _ = await hub.refresh(["memory.used"])
        #expect(hub.hungProbes == [PublicProbe.id])
        f.settings.set(SettingKey<Bool>.sensorsUndocumented, false)   // a rebuild
        hub.rediscover()
        #expect(hub.hungProbes == [PublicProbe.id])
        #expect(made.count == 1)
    }
}

@Suite struct WatchdogLaneCapTests {
    /// Past `maxAbandoned` the lane refuses new limited calls instead of parking more threads;
    /// their `hung` still runs, and unlimited work still runs.
    @Test func aLaneParksOnlySoManyThreads() async {
        let lane = WatchdogLane(label: "test.lane.cap", maxAbandoned: 2)
        let gate = ProbeGate()
        defer { gate.open() }
        let hung = Mutex(0)
        for _ in 0..<2 { lane.run(limit: 0.05, { gate.wait() }, hung: { hung.withLock { $0 += 1 } }) }
        var end = ContinuousClock.now.advanced(by: .seconds(3))
        while hung.withLock({ $0 }) < 2, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(lane.abandonedCalls == 2)
        let ran = Mutex(0)
        for _ in 0..<5 { lane.run(limit: 5, { ran.withLock { $0 += 1 } }, hung: { hung.withLock { $0 += 1 } }) }
        lane.run { ran.withLock { $0 += 10 } }
        end = ContinuousClock.now.advanced(by: .seconds(3))
        while hung.withLock({ $0 }) < 7 || ran.withLock({ $0 }) < 10, ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(hung.withLock { $0 } == 7)                 // refused at once, reported as hung
        #expect(ran.withLock { $0 } == 10)                 // only the unlimited job ran
        #expect(gate.entries == 2)                         // no third thread parked
        #expect(lane.abandonedCalls == 2)
    }
}

@Suite struct CoreAudioRemovalQueueTests {
    /// Removal runs on the injected removal queue, never on the delivery queue, and no real
    /// listener is ever registered.
    @Test func removalRunsOnTheRemovalQueueOnly() async {
        let delivery = DispatchQueue(label: "test.audio.delivery")
        let removal = DispatchQueue(label: "test.audio.removal")
        let which = DispatchSpecificKey<String>()
        delivery.setSpecific(key: which, value: "delivery")
        removal.setSpecific(key: which, value: "removal")
        let seen = Mutex<[String?]>([])
        let hal = CoreAudioListeners.HAL(
            add: { _, _, _, _ in true },
            remove: { _, _, queue, _ in
                #expect(queue === delivery)                // the block is removed from its own queue...
                seen.withLock { $0.append(DispatchQueue.getSpecific(key: which)) }   // ...but from here
            })
        let listeners = CoreAudioListeners(queue: delivery, removalQueue: removal, hal: hal)
        delivery.sync {
            listeners.add(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices) {}
            listeners.add(42, kAudioDevicePropertyVolumeScalar, key: .device(42)) {}
            listeners.add(43, kAudioDevicePropertyDeviceIsRunningSomewhere, key: .running(43)) {}
            listeners.remove(.device(42))                  // from inside the delivery queue, as handlers do
            listeners.removeAll()
        }
        let end = ContinuousClock.now.advanced(by: .seconds(2))
        while seen.withLock({ $0.count }) < 3, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(seen.withLock { $0 } == ["removal", "removal", "removal"])
    }
}

@Suite struct CommandRunnerTimeoutClampTests {
    /// An infinite or huge timeout must not trap converting to whole seconds.
    @Test func anInfiniteTimeoutDoesNotTrap() {
        #expect(CommandRunner.run("/bin/echo", ["ok"], timeout: .infinity)?.contains("ok") == true)
        #expect(CommandRunner.run("/bin/echo", ["ok"], timeout: 1e300)?.contains("ok") == true)
    }
}
