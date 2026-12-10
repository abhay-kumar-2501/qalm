import CoreAudio
import AudioToolbox
import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmSensors

// Finding 2: a probe that never returns must never stop the Island's updates. These tests run
// the hub on real serial queues and watchdog lanes, with fake probes only (no hardware, no real
// CoreAudio listener, no timers firing on their own).

/// A gate a fake probe waits at until the test opens it.
final class ProbeGate: Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let entered = Mutex(0)
    var entries: Int { entered.withLock { $0 } }
    func wait() {
        entered.withLock { $0 += 1 }
        semaphore.wait()
    }
    /// Lets every waiter (now and later) through.
    func open() { for _ in 0..<64 { semaphore.signal() } }
}

final class BlockingProbe: ScriptedProbe, @unchecked Sendable {
    override class var id: String { "test.blocking" }
    override class var metricIDs: [MetricID] { ["cpu.load.total"] }
}

/// A probe whose `discover()` takes `cost` seconds, or waits at `gate`.
final class SlowDiscoveryProbe: ScriptedProbe, @unchecked Sendable {
    override class var id: String { "test.slowDiscovery" }
    override class var metricIDs: [MetricID] { ["display.brightness"] }
    var gate: ProbeGate?
    var cost: TimeInterval = 0
    override func discover() -> [MetricDescriptor] {
        gate?.wait()
        if cost > 0 { Thread.sleep(forTimeInterval: cost) }
        return descriptors
    }
}

/// Measures how long the main thread was really blocked. A heartbeat on the main queue fires
/// every `period`; a beat's gap past the period is blocking, less the lateness a control
/// heartbeat on a background queue saw over the same span (scheduler noise: a busy CI machine
/// delays both, a blocked main thread delays only the first).
final class MainHangWatchdog: @unchecked Sendable {
    private struct Beat { let at: TimeInterval; let late: TimeInterval }
    private struct State {
        var main: [Beat] = []
        var control: [Beat] = []
        var lastMain: TimeInterval?
        var lastControl: TimeInterval?
    }
    let period: TimeInterval = 0.005
    private let state = Mutex(State())
    private let mainBeat: any DispatchSourceTimer
    private let controlBeat: any DispatchSourceTimer

    init() {
        mainBeat = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        controlBeat = DispatchSource.makeTimerSource(flags: .strict, queue: DispatchQueue(label: "test.heartbeat",
                                                                                        qos: .userInteractive))
        for (timer, isMain) in [(mainBeat, true), (controlBeat, false)] {
            timer.schedule(deadline: .now() + period, repeating: period, leeway: .nanoseconds(0))
            timer.setEventHandler { [self] in beat(isMain) }
            timer.resume()
        }
    }

    private func beat(_ isMain: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        state.withLock { s in
            let last = isMain ? s.lastMain : s.lastControl
            if let last {
                let beat = Beat(at: now, late: max(0, now - last - period))
                if isMain { s.main.append(beat) } else { s.control.append(beat) }
            }
            if isMain { s.lastMain = now } else { s.lastControl = now }
        }
    }

    /// The longest real block of the main thread, in seconds.
    var worst: TimeInterval {
        state.withLock { s in
            s.main.map { beat in
                let from = beat.at - beat.late - period, to = beat.at + period
                let noise = s.control.filter { $0.at >= from && $0.at <= to }.map(\.late).max() ?? 0
                return max(0, beat.late - noise)
            }.max() ?? 0
        }
    }
    var pings: Int { state.withLock { $0.main.count } }
    func stop() {
        mainBeat.cancel()
        controlBeat.cancel()
    }
}

/// How long an event may take to reach its subscriber: 100 ms locally, 250 ms on a shared CI
/// machine whose scheduler adds its own delays.
let eventLatencyLimit: TimeInterval = ProcessInfo.processInfo.environment["CI"] == nil ? 0.1 : 0.25

/// Waits on the main actor, letting main-queue work run, until `done()` or the limit.
@MainActor func eventually(_ limit: Duration = .seconds(5), _ done: () -> Bool) async -> Bool {
    let end = ContinuousClock.now.advanced(by: limit)
    while !done() {
        if ContinuousClock.now >= end { return false }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return true
}

/// A hub on real queues: the hub's serial queue and three watchdog lanes, as in the app.
@MainActor func queuedHub(_ factories: [ProbeFactory], hangFloor: TimeInterval, power: FakePower = FakePower(),
                          hardware: any HardwareChangeObserving = NoHardwareChanges()) -> LiveSensorHub {
    let settings = MemorySettings()
    settings.set(SettingKey<Bool>.telemetryKeepHistory, false)
    let directory = temporaryDirectory()
    return LiveSensorHub(power: power, settings: settings, log: Log(), factories: factories,
                         executor: SerialQueueExecutor(queue: DispatchQueue(label: "test.sensors")),
                         slowLane: WatchdogLane(label: "test.sensors.slow"),
                         probeLane: WatchdogLane(label: "test.sensors.probes"),
                         discoveryLane: WatchdogLane(label: "test.sensors.discovery"),
                         hangFloor: hangFloor, timers: ManualTimers(),
                         quarantine: { Quarantine(directory: directory, build: "25F84") },
                         osMajor: 26, force: NoTrackpadForce(), hardware: hardware)
}

@Suite struct WatchdogLaneTests {
    @Test func aStuckCallIsGivenUpOnAndTheWorkBehindItRuns() async {
        let lane = WatchdogLane(label: "test.lane")
        let gate = ProbeGate()
        let log = Mutex<[String]>([])
        lane.run(limit: 0.1, { gate.wait(); log.withLock { $0.append("late") } },
                 hung: { log.withLock { $0.append("hung") } })
        lane.run(limit: 5, { log.withLock { $0.append("second") } }, hung: { log.withLock { $0.append("second hung") } })
        lane.run { log.withLock { $0.append("third") } }
        let end = ContinuousClock.now.advanced(by: .seconds(3))
        while log.withLock({ $0.count }) < 3, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
        let seen = log.withLock { $0 }
        #expect(Set(seen) == ["hung", "second", "third"])
        if let second = seen.firstIndex(of: "second"), let third = seen.firstIndex(of: "third") {
            #expect(second < third)   // order kept
        }
        #expect(lane.abandonedCalls == 1)
        gate.open()
        let late = ContinuousClock.now.advanced(by: .seconds(2))
        while !log.withLock({ $0.contains("late") }), ContinuousClock.now < late { try? await Task.sleep(for: .milliseconds(5)) }
        // The stuck call finishes on its own thread; nothing behind it ran twice.
        #expect(log.withLock { $0.filter { $0 == "second" || $0 == "third" }.count } == 2)
    }

    @Test func aCallWithinItsLimitIsNeverGivenUpOn() async {
        let lane = WatchdogLane(label: "test.lane.ok")
        let done = Mutex(0)
        for _ in 0..<50 { lane.run(limit: 1, { done.withLock { $0 += 1 } }, hung: { Issue.record("gave up on a quick call") }) }
        let end = ContinuousClock.now.advanced(by: .seconds(3))
        while done.withLock({ $0 }) < 50, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(done.withLock { $0 } == 50)
        #expect(lane.abandonedCalls == 0)
    }
}

@MainActor @Suite(.serialized) struct HubWatchdogTests {
    let volume: MetricID = "audio.output.volume"

    func eventProbe() -> EventProbe {
        EventProbe(descriptors: [descriptor("audio.output.volume", maxDemand: .event)], events: true) { [] }
    }

    /// The test asked for: a probe blocked in `sample()` on the real hub queues, and an event
    /// still reaches its subscriber within about 100 ms (250 ms on CI), long before the watchdog gives up.
    @Test func eventsFlowWhileAProbeIsStuck() async {
        let gate = ProbeGate()
        defer { gate.open() }
        let stuck = BlockingProbe(descriptors: [descriptor("cpu.load.total")]) { [.number("cpu.load.total", 1)] }
        stuck.slowRead = { gate.wait() }
        let events = eventProbe()
        let hub = queuedHub([ProbeFactory(BlockingProbe.self) { _ in stuck }, ProbeFactory(EventProbe.self) { _ in events }],
                            hangFloor: 30)
        defer { hub.shutDown() }
        #expect(await eventually { hub.isDiscovered })
        var arrived: [TimeInterval] = []
        let listen = hub.subscribe([volume], demand: .event) { _ in arrived.append(ProcessInfo.processInfo.systemUptime) }
        defer { listen.cancel() }
        #expect(await eventually { events.emit != nil })
        let load = hub.subscribe(["cpu.load.total"], demand: .fast) { _ in }
        defer { load.cancel() }
        #expect(await eventually { gate.entries == 1 })   // the read is stuck in the probe
        for value in 1...5 {
            let sent = ProcessInfo.processInfo.systemUptime
            let emit = events.emit
            DispatchQueue.global().async { emit?([.number("audio.output.volume", Double(value * 10))]) }
            #expect(await eventually(.seconds(2)) { arrived.count == value })
            if let last = arrived.last { #expect(last - sent < eventLatencyLimit, "event \(value) took \(Int((last - sent) * 1000)) ms") }
        }
        #expect(hub.latest(volume)?.value == .number(50))
        #expect(hub.hungProbes.isEmpty)                    // still within its limit
    }

    /// Past its limit the stuck probe is given up on and reported; the fast probe queued behind
    /// it on the same lane still delivers, and the stuck one is never read again.
    @Test func aStuckProbeIsReportedAndTheOthersGoOn() async {
        let gate = ProbeGate()
        defer { gate.open() }
        let stuck = BlockingProbe(descriptors: [descriptor("cpu.load.total")]) { [.number("cpu.load.total", 1)] }
        stuck.slowRead = { gate.wait() }
        let healthy = PublicProbe(descriptors: [descriptor("memory.used", unit: .bytes)]) { [.number("memory.used", 42)] }
        let hub = queuedHub([ProbeFactory(BlockingProbe.self) { _ in stuck }, ProbeFactory(PublicProbe.self) { _ in healthy }],
                            hangFloor: 0.2)
        defer { hub.shutDown() }
        #expect(await eventually { hub.isDiscovered })
        let started = ProcessInfo.processInfo.systemUptime
        let token = hub.subscribe(["cpu.load.total", "memory.used"], demand: .fast) { _ in }
        defer { token.cancel() }
        #expect(await eventually(.seconds(3)) { hub.hungProbes == [BlockingProbe.id] && hub.latest("memory.used") != nil })
        #expect(ProcessInfo.processInfo.systemUptime - started < 1.5)
        #expect(hub.latest("cpu.load.total") == nil)
        _ = await hub.refresh(["cpu.load.total", "memory.used"])   // the stuck probe is skipped
        #expect(gate.entries == 1)
        gate.open()
        _ = await eventually(.milliseconds(200)) { false }         // its late answer is dropped
        #expect(hub.latest("cpu.load.total") == nil)
    }

    /// A probe whose discovery never returns is skipped; the catalogue still arrives.
    @Test func aStuckDiscoveryIsSkipped() async {
        let gate = ProbeGate()
        defer { gate.open() }
        let stuck = SlowDiscoveryProbe(descriptors: [descriptor("display.brightness")]) { [.number("display.brightness", 50)] }
        stuck.gate = gate
        let healthy = PublicProbe(descriptors: [descriptor("memory.used", unit: .bytes)]) { [.number("memory.used", 42)] }
        let hub = queuedHub([ProbeFactory(SlowDiscoveryProbe.self) { _ in stuck }, ProbeFactory(PublicProbe.self) { _ in healthy }],
                            hangFloor: 0.2)
        defer { hub.shutDown() }
        #expect(await eventually(.seconds(3)) { hub.isDiscovered })
        #expect(hub.descriptor("memory.used") != nil)
        #expect(hub.descriptor("display.brightness") == nil)
        #expect(hub.hungProbes == [SlowDiscoveryProbe.id])
    }

    /// H4 (sleep and wake, lock and unlock, display changes that rediscover) and H7 (rapid audio
    /// and device changes), with fakes: the main thread never blocks for more than 100 ms and
    /// every volume change still arrives.
    @Test func theMainThreadStaysResponsiveThroughWakesAndAudioStorms() async {
        let power = FakePower()
        let hardware = ManualHardware()
        let audio = FakeAudio(realDelay: true, readCost: 0.03)   // a busy coreaudiod
        let gate = ProbeGate()
        defer { gate.open() }
        let stuck = BlockingProbe(descriptors: [descriptor("cpu.load.total")]) { [.number("cpu.load.total", 1)] }
        stuck.slowRead = { gate.wait() }
        let factories = [
            ProbeFactory(AudioProbe.self) { _ in AudioProbe(backend: audio.backend) },
            ProbeFactory(SlowDiscoveryProbe.self) { _ in
                let display = SlowDiscoveryProbe(descriptors: [descriptor("display.brightness")]) {
                    [.number("display.brightness", 50)]
                }
                display.cost = 0.05                                  // a display rediscovery that takes a while
                return display
            },
            ProbeFactory(BlockingProbe.self) { _ in stuck },
        ]
        let hub = queuedHub(factories, hangFloor: 0.3, power: power, hardware: hardware)
        defer { hub.shutDown() }
        #expect(await eventually { hub.isDiscovered })
        var volumes = 0
        let listen = hub.subscribe([volume, "audio.clients", "audio.output.device"], demand: .event) { readings in
            volumes += readings.filter { $0.id == "audio.output.volume" }.count
        }
        defer { listen.cancel() }
        let live = hub.subscribe(["display.brightness", "cpu.load.total"], demand: .live) { _ in }
        defer { live.cancel() }
        #expect(await eventually { audio.isListening })

        let watchdog = MainHangWatchdog()
        // H4: sleep, wake, lock, unlock; every wake posts a display change that rediscovers.
        for _ in 0..<8 {
            power.isScreenAsleepOrLocked = true
            hardware.fire(.displays)
            power.isScreenAsleepOrLocked = false
            hardware.fire(.displays)
            try? await Task.sleep(for: .milliseconds(10))
        }
        // H7: apps starting and stopping sounds, devices coming and going, volume keys held.
        let presses = 150
        let storm = Task.detached {
            for i in 0..<presses {
                audio.topology.processes = i.isMultiple(of: 2) ? [100, 101, UInt32(200 + i)] : [100]
                if i.isMultiple(of: 10) { audio.topology.inputDevices = i.isMultiple(of: 20) ? [20, 21] : [20] }
                audio.system.fireAsync(kAudioHardwarePropertyProcessObjectList)
                audio.devices.fireAsync(kAudioProcessPropertyIsRunningOutput)
                if i.isMultiple(of: 25) { audio.system.fireAsync(kAudioHardwarePropertyDevices) }
                audio.devices.fireAsync(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
                usleep(2_000)
            }
        }
        for _ in 0..<10 {
            hardware.fire(.displays)
            try? await Task.sleep(for: .milliseconds(20))
        }
        await storm.value
        // One volume listener per default device (output and input) fires per press.
        let expected = presses * 2
        #expect(await eventually(.seconds(5)) { volumes >= expected }, "\(volumes) of \(expected) volume changes arrived")
        #expect(await eventually(.seconds(3)) { hub.isDiscovered && hub.descriptor("display.brightness") != nil })
        watchdog.stop()
        #expect(watchdog.pings > 20)
        #expect(watchdog.worst < 0.1, "the main thread was blocked for \(Int(watchdog.worst * 1000)) ms")
        #expect(hub.hungProbes == [BlockingProbe.id])       // the stuck read was given up on, nothing else
    }
}
