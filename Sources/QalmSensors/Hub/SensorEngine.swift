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

    // MARK: Sampling

    /// One read of each probe. Probes read only on request are skipped. `fresh` (an explicit
    /// `refresh`) ignores `minimumInterval`.
    func sample(_ probeIDs: [String], fresh: Bool = false) -> Tick {
        var tick = Tick()
        for id in probeIDs {
            guard let runner = runners[id], !runner.probe.isOnDemandOnly else { continue }
            let now = clock()
            if !fresh, let last = runner.lastSample, runner.probe.minimumInterval > 0,
               now - last < runner.probe.minimumInterval {
                continue   // fresh enough: the hub already holds these values
            }
            let started = clock()
            let raw = runner.probe.sample()
            let elapsed = clock() - started
            tick.sampledProbes += 1
            runner.lastSample = now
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
        return tick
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
