import Foundation
import QalmCore

/// The probe side of the hub. Confined to the sensor executor: every method is called from
/// there only, so no locks are needed (`@unchecked Sendable` for that reason).
final class SensorEngine: @unchecked Sendable {
    struct Discovery: Sendable {
        var descriptors: [String: [MetricDescriptor]] = [:]   // by probe ID, in factory order
        var order: [String] = []
        var eventProbes: Set<String> = []
        var quarantined: [String] = []                          // skipped: off until the build changes
        var failedSelfTest: [String] = []
        var hidden: [String] = []                               // discover() returned []
        var initial: [MetricReading] = []                       // first samples taken by the inflight check
        var onDemand: [MetricID: OnDemandRead] = [:]            // metrics read only on request
    }

    struct Tick: Sendable {
        var readings: [MetricReading] = []
        /// Metrics whose probe failed this read and that had a value before.
        var stale: [MetricID] = []
        /// Probes demoted by this tick, with their new demotion count.
        var demoted: [String: Int] = [:]
        var sampledProbes = 0

        mutating func merge(_ other: Tick) {
            readings += other.readings
            stale += other.stale
            demoted.merge(other.demoted) { max($0, $1) }
            sampledProbes += other.sampledProbes
        }
    }

    private final class Runner {
        let probe: any SensorProbe
        let isUndocumented: Bool
        var descriptors: [MetricID: MetricDescriptor] = [:]
        var overruns = 0
        var demotions = 0
        var lastSample: TimeInterval?
        var lastReadings: [MetricReading] = []
        var eventsRunning = false
        /// A slow-lane read is out; no second one starts until it comes back.
        var slowReadInFlight = false
        init(probe: any SensorProbe, isUndocumented: Bool) {
            self.probe = probe
            self.isUndocumented = isUndocumented
        }
    }

    /// OS major versions on which the undocumented probes were verified (SENSORS.md: macOS 26).
    static let knownMajorVersions: Set<Int> = [26]
    /// Consecutive overruns before a probe is demoted one tier (spec 4.1).
    static let overrunLimit = 3
    /// Seconds before the second self-test sample of a probe whose first sample was empty.
    static let selfTestRetryDelay: TimeInterval = 1.1

    private var runners: [String: Runner] = [:]
    private let clock: SensorClock
    private let log: Log
    private let osMajor: Int

    init(clock: @escaping SensorClock = monotonicClock, log: Log = Log(),
         osMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) {
        self.clock = clock
        self.log = log
        self.osMajor = osMajor
    }

    // MARK: Discovery

    func discover(_ factories: [ProbeFactory], options: SensorOptions, quarantine: Quarantine?) -> Discovery {
        var result = Discovery()
        for factory in factories {
            if factory.isUndocumented {
                guard options.undocumented else { continue }   // never constructed (4.4)
                if let quarantine, quarantine.isQuarantined(factory.id) {
                    result.quarantined.append(factory.id)
                    continue
                }
            }
            let probe = factory.make(options)
            let runner = Runner(probe: probe, isUndocumented: factory.isUndocumented)
            let checked = factory.isUndocumented && (quarantine?.needsCheck(factory.id) ?? false)
            let selfTest = factory.isUndocumented && !Self.knownMajorVersions.contains(osMajor)
            if checked { quarantine?.markInflight(factory.id) }
            let descriptors = probe.discover()
            for d in descriptors { runner.descriptors[d.id] = d }
            if descriptors.isEmpty {
                if checked { quarantine?.markOK(factory.id) }
                result.hidden.append(factory.id)
                continue
            }
            if checked || selfTest {
                var first = probe.sample()
                // Rate probes (IOReport, tick deltas) have nothing to report right after
                // discover(); give them one interval before judging the self-test.
                if selfTest && first.isEmpty {
                    Thread.sleep(forTimeInterval: Self.selfTestRetryDelay)
                    first = probe.sample()
                }
                let accepted = filter(first, runner)
                if selfTest && (first.isEmpty || accepted.count != first.count) {
                    quarantine?.markQuarantined(factory.id)
                    result.failedSelfTest.append(factory.id)
                    log.info("probe \(public: factory.id) failed its self-test on macOS \(public: osMajor); hidden", category: "sensors")
                    continue
                }
                if checked { quarantine?.markOK(factory.id) }
                runner.lastSample = clock()
                runner.lastReadings = accepted
                result.initial += accepted
            }
            runners[factory.id] = runner
            result.order.append(factory.id)
            result.descriptors[factory.id] = descriptors
            if probe.hasEvents { result.eventProbes.insert(factory.id) }
            for d in descriptors { if let mode = probe.onDemand[d.id] { result.onDemand[d.id] = mode } }
        }
        return result
    }

    /// Discovers `factories` again (hardware changed): their old probes stop their listeners and
    /// are dropped, then each is constructed and discovered as at start. Every other probe keeps
    /// running with its state. The result covers only `factories`.
    func rediscover(_ factories: [ProbeFactory], options: SensorOptions, quarantine: Quarantine?) -> Discovery {
        for factory in factories {
            stopEvents(factory.id)
            runners.removeValue(forKey: factory.id)
        }
        return discover(factories, options: options, quarantine: quarantine)
    }

    // MARK: Sampling

    /// A probe budget above this marks a slow read (a command-line tool, a registry walk). Such
    /// probes are sampled on the hub's slow lane so they never hold up the fast probes.
    static let slowLaneBudget: TimeInterval = 0.050

    /// True when `probe` belongs on the slow lane: over the fast budget and without event
    /// listeners (a probe with listeners keeps all its calls on the hub's queue).
    static func isSlowLane(_ probe: any SensorProbe) -> Bool {
        probe.budget > slowLaneBudget && !probe.hasEvents
    }

    /// One slow-lane read handed out by `sampleFast`: run `read()` off the hub's queue, then give
    /// the result to `finishSlow` on it.
    struct SlowRead: Sendable {
        let probeID: String
        let probe: any SensorProbe
        let clock: SensorClock

        func read() -> (raw: [MetricReading], elapsed: TimeInterval) {
            let started = clock()
            let raw = probe.sample()
            return (raw, clock() - started)
        }
    }

    /// One read of each probe. Probes read only on request are skipped. `fresh` (an explicit
    /// `refresh`) ignores `minimumInterval`. Every probe is read here, on the caller.
    func sample(_ probeIDs: [String], fresh: Bool = false) -> Tick {
        sampleFast(probeIDs, fresh: fresh, deferSlow: false).tick
    }

    /// Reads the fast probes now and returns the slow ones that are due as `SlowRead`s for the
    /// slow lane (unless `deferSlow` is false, then everything is read now). A slow probe with a
    /// read already out is skipped: its result is on the way.
    func sampleFast(_ probeIDs: [String], fresh: Bool = false, deferSlow: Bool = true) -> (tick: Tick, slow: [SlowRead]) {
        var tick = Tick()
        var slow: [SlowRead] = []
        for id in probeIDs {
            guard let runner = runners[id], !runner.probe.isOnDemandOnly, !runner.slowReadInFlight else { continue }
            let now = clock()
            if !fresh, let last = runner.lastSample, runner.probe.minimumInterval > 0,
               now - last < runner.probe.minimumInterval {
                continue   // fresh enough: the hub already holds these values
            }
            runner.lastSample = now
            if deferSlow, Self.isSlowLane(runner.probe) {
                runner.slowReadInFlight = true
                slow.append(SlowRead(probeID: id, probe: runner.probe, clock: clock))
                continue
            }
            let started = clock()
            let raw = runner.probe.sample()
            accept(raw, elapsed: clock() - started, id: id, runner: runner, into: &tick)
        }
        return (tick, slow)
    }

    /// Takes back a slow-lane read: the same overrun, range and staleness rules as `sample`.
    func finishSlow(_ read: SlowRead, raw: [MetricReading], elapsed: TimeInterval) -> Tick {
        var tick = Tick()
        // The catalogue may have been rebuilt meanwhile: only the runner that handed it out counts.
        guard let runner = runners[read.probeID], runner.probe === read.probe else { return tick }
        runner.slowReadInFlight = false
        accept(raw, elapsed: elapsed, id: read.probeID, runner: runner, into: &tick)
        return tick
    }

    private func accept(_ raw: [MetricReading], elapsed: TimeInterval, id: String, runner: Runner,
                        into tick: inout Tick) {
        tick.sampledProbes += 1
        if elapsed > runner.probe.budget {
            runner.overruns += 1
            if runner.overruns >= Self.overrunLimit {
                runner.overruns = 0
                runner.demotions += 1
                tick.demoted[id] = runner.demotions
                log.info("probe \(public: id) overran its \(public: Int(runner.probe.budget * 1000)) ms budget 3 times; demoted",
                         category: "sensors")
            }
        } else {
            runner.overruns = 0
        }
        let accepted = filter(raw, runner)
        if accepted.isEmpty {
            tick.stale += runner.lastReadings.map(\.id)
            runner.lastReadings = []
        } else {
            // Metrics that were present last time but are missing now are stale too.
            let now = Set(accepted.map(\.id))
            tick.stale += runner.lastReadings.map(\.id).filter { !now.contains($0) }
            runner.lastReadings = accepted
            tick.readings += accepted
        }
    }

    /// Range-checks values from undocumented sources and drops readings for undeclared IDs.
    private func filter(_ readings: [MetricReading], _ runner: Runner) -> [MetricReading] {
        readings.filter { reading in
            guard let d = runner.descriptors[reading.id] else { return false }
            guard d.source.isUndocumented || runner.isUndocumented else { return true }
            return RangeCheck.accepts(reading.value, unit: d.unit)
        }
    }

    /// The probe instance, for an on-demand read the hub runs off this queue.
    func probeForRequest(_ probeID: String) -> (any SensorProbe)? { runners[probeID]?.probe }

    /// Filters on-demand readings like samples (declared IDs, range checks) without touching
    /// the probe's scheduled state.
    func acceptOnDemand(_ probeID: String, _ readings: [MetricReading]) -> [MetricReading] {
        guard let runner = runners[probeID] else { return [] }
        return filter(readings, runner)
    }

    /// Filters event readings the same way and remembers them as the probe's latest.
    func ingestEvent(_ probeID: String, _ readings: [MetricReading]) -> [MetricReading] {
        guard let runner = runners[probeID] else { return [] }
        let accepted = filter(readings, runner)
        guard !accepted.isEmpty else { return [] }
        let ids = Set(accepted.map(\.id))
        runner.lastReadings = runner.lastReadings.filter { !ids.contains($0.id) } + accepted
        return accepted
    }

    // MARK: Events

    func startEvents(_ probeID: String, _ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        guard let runner = runners[probeID], runner.probe.hasEvents, !runner.eventsRunning else { return }
        runner.eventsRunning = true
        runner.probe.startEvents(emit)
    }

    func stopEvents(_ probeID: String) {
        guard let runner = runners[probeID], runner.eventsRunning else { return }
        runner.eventsRunning = false
        runner.probe.stopEvents()
    }

    func demotions(_ probeID: String) -> Int { runners[probeID]?.demotions ?? 0 }

    /// Stops every listener and drops every probe (Quit, sensors off, catalogue rebuild).
    func shutDown() {
        for id in runners.keys { stopEvents(id) }
        runners.removeAll()
    }
}
