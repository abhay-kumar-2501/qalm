import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// Records the thread and the overlap of every system read the power probes make.
private final class ReadRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0, _onMain = 0, _running = 0, _maxRunning = 0
    var calls: Int { lock.withLock { _calls } }
    var onMain: Int { lock.withLock { _onMain } }
    var maxRunning: Int { lock.withLock { _maxRunning } }

    /// One read: counted, thread-checked, and held open briefly so an overlap would show.
    func read<T>(_ value: T) -> T {
        lock.withLock {
            _calls += 1
            if Thread.isMainThread { _onMain += 1 }
            _running += 1
            _maxRunning = max(_maxRunning, _running)
        }
        sched_yield()    // gives another thread the chance to overlap; not a wait for a result
        lock.withLock { _running -= 1 }
        return value
    }
}

private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var batches: [[MetricReading]] = []
    let arrived: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation
    init() { (arrived, signal) = AsyncStream<Void>.makeStream() }
    var emit: @Sendable ([MetricReading]) -> Void {
        { [self] readings in lock.withLock { batches.append(readings) }; signal.yield() }
    }
    var all: [[MetricReading]] { lock.withLock { batches } }
}

@MainActor @Suite struct PowerEventsOffMainTests {
    private func sourcesProbe(_ recorder: ReadRecorder) -> PowerSourcesProbe {
        PowerSourcesProbe(reads: .init(
            battery: { recorder.read(["Current Capacity": 50, "Max Capacity": 100, "Is Charging": false]) },
            adapter: { recorder.read(nil) },
            providing: { recorder.read("Battery Power") },
            lowPower: { recorder.read(false) }))
    }

    @Test func aPowerSourceEventIsSampledOffTheMainThread() async {
        let recorder = ReadRecorder()
        let probe = sourcesProbe(recorder)
        let collector = Collector()
        var arrived = collector.arrived.makeAsyncIterator()
        probe.powerSourcesChanged(collector.emit)          // as the IOPS callback does, on main
        await arrived.next()
        #expect(recorder.calls == 4)
        #expect(recorder.onMain == 0)
        #expect(collector.all.first?.contains { $0.id == "battery.percent" } == true)
    }

    @Test func eventSamplesAndLaneSamplesNeverOverlap() async {
        let recorder = ReadRecorder()
        let probe = sourcesProbe(recorder)
        let collector = Collector()
        var arrived = collector.arrived.makeAsyncIterator()
        for _ in 0..<5 { probe.powerSourcesChanged(collector.emit) }
        // The hub's lane reads at the same time, from other threads.
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<5 { group.addTask { _ = probe.sample() } }
        }
        await arrived.next()                               // (a burst of events may share one sample)
        #expect(recorder.calls >= 4)
        #expect(recorder.maxRunning == 1)
    }

    @Test func aBatteryHealthEventReadsTheRegistryOffTheMainThread() async {
        let recorder = ReadRecorder()
        let probe = BatteryHealthProbe(readFresh: { _ in
            recorder.read(["ChargerData": ["ChargingCurrent": 1000, "ChargingVoltage": 4000], "AppleRawCurrentCapacity": 800])
        })
        let collector = Collector()
        var arrived = collector.arrived.makeAsyncIterator()
        probe.powerSourcesChanged(collector.emit)
        await arrived.next()
        #expect(recorder.calls == 1)
        #expect(recorder.onMain == 0)
        let ids = Set(collector.all.first?.map(\.id) ?? [])
        #expect(ids == ["battery.chargerData", "battery.rawCharge"])
    }

    @Test func aBurstOfEventsSharesOneQueuedRead() {
        let gate = EventGate()
        let first = gate.enqueue()
        #expect(first != nil)
        #expect(gate.enqueue() == nil)                     // one is already queued
        #expect(gate.begin(first!))
        #expect(gate.enqueue() != nil)                     // a change during the read queues the next
    }

    @Test func aReadQueuedBeforeStopEmitsNothing() {
        let gate = EventGate()
        let epoch = gate.enqueue()!
        gate.stop()
        #expect(!gate.begin(epoch))
        #expect(gate.enqueue() != nil)                     // and a later start works again
    }
}
