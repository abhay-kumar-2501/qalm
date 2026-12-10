import Foundation
import QalmCore

/// The probe side of the hub. Its state is confined to the hub's queue (`lanes.hub`): every
/// method is called from there only, so no locks are needed (`@unchecked Sendable` for that
/// reason). It never calls into a probe on that queue: discovery, reads and listeners run on
/// the lanes, each call under the lanes' hang watchdog, and the results come back to the hub's
/// queue. So the hub's queue, which delivers every event reading, never waits for a probe.
final class SensorEngine: @unchecked Sendable {
    struct Discovery: Sendable {
        var descriptors: [String: [MetricDescriptor]] = [:]   // by probe ID, in factory order
        var order: [String] = []
        var eventProbes: Set<String> = []
        var quarantined: [String] = []                          // skipped: off until the build changes
        var failedSelfTest: [String] = []
        var hidden: [String] = []                               // discover() returned []
        var hung: [String] = []                                 // discovery never returned: skipped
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

    /// Where the engine's work runs. `hub` is the engine's own queue; the others run calls into
    /// probes. All inline in tests.
    struct Lanes: Sendable {
        var hub: any SensorExecutor
        /// Fast reads and event listeners, one probe call at a time.
        var probes: any SensorExecutor
        /// Slow reads (command-line tools), so they never hold up the fast ones.
        var slow: any SensorExecutor
        /// `discover()` and the first-run checks (a self-test sleeps 1.1 s).
        var discovery: any SensorExecutor

        static func all(_ executor: any SensorExecutor) -> Lanes {
            Lanes(hub: executor, probes: executor, slow: executor, discovery: executor)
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
        /// The read that is out; no second one starts until it comes back or is given up on.
        var inflight: ReadTicket?
        /// Where a call into this probe never returned; it is never read again. Only a hang in
        /// `startEvents`/`stopEvents` also stops `stopEvents` from being sent.
        var hangSite: HangSite?
        var hung: Bool { hangSite != nil }
        init(probe: any SensorProbe, isUndocumented: Bool) {
            self.probe = probe
            self.isUndocumented = isUndocumented
        }
    }

    /// Which call into a probe the watchdog gave up on.
    enum HangSite: Sendable { case read, listeners }

    /// One read handed out; resolved once, by its result or by the watchdog. Hub queue only.
    final class ReadTicket: @unchecked Sendable {
        fileprivate var resolved = false
    }

    /// OS major versions on which the undocumented probes were verified (SENSORS.md: macOS 26).
    static let knownMajorVersions: Set<Int> = [26]
    /// Consecutive overruns before a probe is demoted one tier (spec 4.1).
    static let overrunLimit = 3
    /// Seconds before the second self-test sample of a probe whose first sample was empty.
    static let selfTestRetryDelay: TimeInterval = 1.1
    /// A call into a probe is given up on after this many times its budget...
    static let hangFactor: TimeInterval = 5
    /// ...and never sooner than this.
    static let defaultHangFloor: TimeInterval = 2

    let lanes: Lanes
    private var runners: [String: Runner] = [:]
    private let clock: SensorClock
    private let log: Log
    private let osMajor: Int
    private let hangFloor: TimeInterval
    /// Bumped by `shutDown`: a discovery started before it installs nothing.
    private var epoch = 0
    /// Factory IDs the watchdog gave up on this session. Kept across rebuilds and rediscoveries:
    /// such a probe is never made again, so it can't park one more thread each time.
    private(set) var sessionHung: Set<String> = []
    /// Told (on the hub's queue) about every probe the watchdog gave up on.
    var onHung: (@Sendable (String) -> Void)?

    init(clock: @escaping SensorClock = monotonicClock, log: Log = Log(),
         osMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
         lanes: Lanes = .all(InlineExecutor()), hangFloor: TimeInterval = defaultHangFloor) {
        self.clock = clock
        self.log = log
        self.osMajor = osMajor
        self.lanes = lanes
        self.hangFloor = hangFloor
    }

    /// How long one call into `probe` may take before the watchdog gives up on it.
    func hangLimit(_ probe: any SensorProbe) -> TimeInterval {
        max(Self.hangFactor * probe.budget, hangFloor)
    }

    // MARK: Discovery

    /// What discovering one factory found, on the discovery lane.
    private enum Found: Sendable {
        case hidden
        case failedSelfTest
        case ready(descriptors: [MetricDescriptor], initial: [MetricReading]?)
    }

    /// Discovers `factories` one after another on the discovery lane and calls `done` on the
    /// hub's queue with the result. A probe whose discovery never returns is skipped (`hung`)
    /// after its limit; the rest still go ahead. Starts on the hub's queue.
    func discover(_ factories: [ProbeFactory], options: SensorOptions, quarantine: Quarantine?,
                  done: @escaping @Sendable (Discovery) -> Void) {
        step(ArraySlice(factories), options: options, quarantine: quarantine, epoch: epoch,
             result: Discovery(), done: done)
    }

    /// The same, for tests with inline lanes: the result is there when it returns.
    func discover(_ factories: [ProbeFactory], options: SensorOptions, quarantine: Quarantine?) -> Discovery {
        let box = DiscoveryBox()
        discover(factories, options: options, quarantine: quarantine) { box.value = $0 }
        return box.value ?? Discovery()
    }

    private func step(_ remaining: ArraySlice<ProbeFactory>, options: SensorOptions, quarantine: Quarantine?,
                      epoch: Int, result: Discovery, done: @escaping @Sendable (Discovery) -> Void) {
        guard epoch == self.epoch else { return }   // shut down meanwhile: nobody wants it
        guard let factory = remaining.first else { return done(result) }
        let rest = remaining.dropFirst()
        var result = result
        if factory.isUndocumented {
            guard options.undocumented else {   // never constructed (4.4)
                return step(rest, options: options, quarantine: quarantine, epoch: epoch, result: result, done: done)
            }
            if let quarantine, quarantine.isQuarantined(factory.id) {
                result.quarantined.append(factory.id)
                return step(rest, options: options, quarantine: quarantine, epoch: epoch, result: result, done: done)
            }
        }
        if sessionHung.contains(factory.id) {   // hung earlier this session: never again
            result.hung.append(factory.id)
            return step(rest, options: options, quarantine: quarantine, epoch: epoch, result: result, done: done)
        }
        // Constructing a probe only stores its settings; every call into it runs on a lane.
        let probe = factory.make(options)
        let checked = factory.isUndocumented && (quarantine?.needsCheck(factory.id) ?? false)
        let selfTest = factory.isUndocumented && !Self.knownMajorVersions.contains(osMajor)
        // One hang limit, plus the self-test's retry wait only when a self-test runs.
        let limit = hangLimit(probe) + (selfTest ? Self.selfTestRetryDelay : 0)
        let resolved = ReadTicket()
        let hub = lanes.hub
        let soFar = result
        let finish: @Sendable (Found?) -> Void = { [self] found in
            hub.run { [self] in
                guard !resolved.resolved else { return }   // a late answer after the watchdog
                resolved.resolved = true
                var result = soFar
                install(factory, probe, found, epoch: epoch, into: &result)
                step(rest, options: options, quarantine: quarantine, epoch: epoch, result: result, done: done)
            }
        }
        let log = self.log, osMajor = self.osMajor
        lanes.discovery.run(limit: limit, {
            finish(Self.discoverOne(factory, probe, checked: checked, selfTest: selfTest, quarantine: quarantine,
                                    log: log, osMajor: osMajor))
        }, hung: { finish(nil) })
    }

    /// Runs on the discovery lane: `discover()` and, for a first run or an unknown OS, the
    /// first samples. Touches no engine state.
    private static func discoverOne(_ factory: ProbeFactory, _ probe: any SensorProbe, checked: Bool, selfTest: Bool,
                                    quarantine: Quarantine?, log: Log, osMajor: Int) -> Found {
        if checked { quarantine?.markInflight(factory.id) }
        let descriptors = probe.discover()
        if descriptors.isEmpty {
            if checked { quarantine?.markOK(factory.id) }
            return .hidden
        }
        guard checked || selfTest else { return .ready(descriptors: descriptors, initial: nil) }
        let declared = Dictionary(descriptors.map { ($0.id, $0) }) { _, last in last }
        var first = probe.sample()
        // Rate probes (IOReport, tick deltas) have nothing to report right after discover();
        // give them one interval before judging the self-test. This is the discovery lane, so
        // the wait holds up no reading and no event.
        if selfTest && first.isEmpty {
            Thread.sleep(forTimeInterval: selfTestRetryDelay)
            first = probe.sample()
        }
        let accepted = filter(first, declared: declared, undocumented: factory.isUndocumented)
        if selfTest && (first.isEmpty || accepted.count != first.count) {
            quarantine?.markQuarantined(factory.id)
            log.info("probe \(public: factory.id) failed its self-test on macOS \(public: osMajor); hidden", category: "sensors")
            return .failedSelfTest
        }
        if checked { quarantine?.markOK(factory.id) }
        return .ready(descriptors: descriptors, initial: accepted)
    }

    /// On the hub's queue: takes what one factory's discovery found into the engine.
    private func install(_ factory: ProbeFactory, _ probe: any SensorProbe, _ found: Found?, epoch: Int,
                         into result: inout Discovery) {
        guard epoch == self.epoch else { return }
        switch found {
        case nil:
            // Discovery never came back. An undocumented probe's quarantine entry stays
            // `inflight`, so the next launch treats it like a crash.
            result.hung.append(factory.id)
            sessionHung.insert(factory.id)
            log.info("probe \(public: factory.id) did not finish discovery; skipped", category: "sensors")
            onHung?(factory.id)
        case .hidden:
            result.hidden.append(factory.id)
        case .failedSelfTest:
            result.failedSelfTest.append(factory.id)
        case .ready(let descriptors, let initial):
            let runner = Runner(probe: probe, isUndocumented: factory.isUndocumented)
            for d in descriptors { runner.descriptors[d.id] = d }
            if let initial {
                runner.lastSample = clock()
                runner.lastReadings = initial
                result.initial += initial
            }
            if runners[factory.id] != nil { stopEvents(factory.id) }   // an older rediscovery's
            runners[factory.id] = runner
            result.order.append(factory.id)
            result.descriptors[factory.id] = descriptors
            if probe.hasEvents { result.eventProbes.insert(factory.id) }
            for d in descriptors { if let mode = probe.onDemand[d.id] { result.onDemand[d.id] = mode } }
        }
    }

    /// Discovers `factories` again (hardware changed): their old probes stop their listeners and
    /// are dropped, then each is constructed and discovered as at start. Every other probe keeps
    /// running with its state. The result covers only `factories`.
    func rediscover(_ factories: [ProbeFactory], options: SensorOptions, quarantine: Quarantine?,
                    done: @escaping @Sendable (Discovery) -> Void) {
        for factory in factories {
            stopEvents(factory.id)
            runners.removeValue(forKey: factory.id)
        }
        discover(factories, options: options, quarantine: quarantine, done: done)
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
    /// probes are sampled on the slow lane so they never hold up the fast probes.
    static let slowLaneBudget: TimeInterval = 0.050

    /// True when `probe` belongs on the slow lane: over the fast budget and without event
    /// listeners (a probe with listeners keeps all its calls on the probe lane).
    static func isSlowLane(_ probe: any SensorProbe) -> Bool {
        probe.budget > slowLaneBudget && !probe.hasEvents
    }

    /// One read handed out by `beginReads`: run `read()` on its lane, then give the result to
    /// `finish` (or, when the watchdog gave up on it, `abandon`) on the hub's queue.
    struct Read: Sendable {
        let probeID: String
        let probe: any SensorProbe
        let clock: SensorClock
        let isSlow: Bool
        /// Seconds before the watchdog gives up on the read.
        let limit: TimeInterval
        let ticket: ReadTicket

        func read() -> (raw: [MetricReading], elapsed: TimeInterval) {
            let started = clock()
            let raw = probe.sample()
            return (raw, clock() - started)
        }
    }

    /// Hands out one read of each due probe; nothing is read here. Probes read only on request
    /// are skipped, and so is a probe with a read still out (its result is on the way) or one
    /// that hung. `fresh` (an explicit `refresh`) ignores `minimumInterval`.
    func beginReads(_ probeIDs: [String], fresh: Bool = false) -> [Read] {
        var reads: [Read] = []
        for id in probeIDs {
            guard let runner = runners[id], !runner.probe.isOnDemandOnly, runner.inflight == nil, !runner.hung
            else { continue }
            let now = clock()
            if !fresh, let last = runner.lastSample, runner.probe.minimumInterval > 0,
               now - last < runner.probe.minimumInterval {
                continue   // fresh enough: the hub already holds these values
            }
            runner.lastSample = now
            let ticket = ReadTicket()
            runner.inflight = ticket
            reads.append(Read(probeID: id, probe: runner.probe, clock: clock, isSlow: Self.isSlowLane(runner.probe),
                              limit: hangLimit(runner.probe), ticket: ticket))
        }
        return reads
    }

    /// Takes back a read: the overrun, range and staleness rules. nil when the read was already
    /// given up on (a late result after a hang); an empty tick when the catalogue was rebuilt
    /// meanwhile (only the runner that handed it out counts).
    func finish(_ read: Read, raw: [MetricReading], elapsed: TimeInterval) -> Tick? {
        guard !read.ticket.resolved else { return nil }
        read.ticket.resolved = true
        var tick = Tick()
        guard let runner = runners[read.probeID], runner.probe === read.probe else { return tick }
        if runner.inflight === read.ticket { runner.inflight = nil }
        accept(raw, elapsed: elapsed, id: read.probeID, runner: runner, into: &tick)
        return tick
    }

    /// The watchdog gave up on a read: the probe is never read again, its values go stale.
    /// nil when the read had already come back.
    func abandon(_ read: Read) -> Tick? {
        guard !read.ticket.resolved else { return nil }
        read.ticket.resolved = true
        var tick = Tick()
        guard let runner = runners[read.probeID], runner.probe === read.probe else { return tick }
        markHung(read.probeID, runner, at: .read)
        tick.stale += runner.lastReadings.map(\.id)
        runner.lastReadings = []
        return tick
    }

    private func markHung(_ id: String, _ runner: Runner, at site: HangSite) {
        sessionHung.insert(id)
        guard !runner.hung else { return }
        runner.hangSite = site
        log.info("probe \(public: id) did not return within \(public: Int(hangLimit(runner.probe) * 1000)) ms; skipped",
                 category: "sensors")
        onHung?(id)
    }

    /// Probes the watchdog gave up on this session (tests, Diagnostics).
    var hungProbes: Set<String> { sessionHung }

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
        Self.filter(readings, declared: runner.descriptors, undocumented: runner.isUndocumented)
    }

    private static func filter(_ readings: [MetricReading], declared: [MetricID: MetricDescriptor],
                               undocumented: Bool) -> [MetricReading] {
        readings.filter { reading in
            guard let d = declared[reading.id] else { return false }
            guard d.source.isUndocumented || undocumented else { return true }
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

    /// Installs the probe's listeners on the probe lane, under the watchdog.
    func startEvents(_ probeID: String, _ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        guard let runner = runners[probeID], runner.probe.hasEvents, !runner.eventsRunning, !runner.hung else { return }
        runner.eventsRunning = true
        call(probeID, runner) { $0.startEvents(emit) }
    }

    /// Removes the probe's listeners on the probe lane, under the watchdog. A probe that hung
    /// in a read still gets it (its listeners must not leak); one that hung in `startEvents` or
    /// `stopEvents` is not called again.
    func stopEvents(_ probeID: String) {
        guard let runner = runners[probeID], runner.eventsRunning else { return }
        runner.eventsRunning = false
        guard runner.hangSite != .listeners else { return }
        call(probeID, runner) { $0.stopEvents() }
    }

    /// One call into a probe on the probe lane; a call that never returns marks the probe hung.
    private func call(_ probeID: String, _ runner: Runner, _ body: @escaping @Sendable (any SensorProbe) -> Void) {
        let probe = runner.probe
        let hub = lanes.hub
        lanes.probes.run(limit: hangLimit(probe), { body(probe) }, hung: { [self] in
            hub.run { [self] in
                // The runner may be gone (shutDown): the probe is still never made again.
                guard let runner = runners[probeID], runner.probe === probe else {
                    sessionHung.insert(probeID)
                    onHung?(probeID)
                    return
                }
                markHung(probeID, runner, at: .listeners)
            }
        })
    }

    func demotions(_ probeID: String) -> Int { runners[probeID]?.demotions ?? 0 }

    /// Stops every listener and drops every probe (Quit, sensors off, catalogue rebuild). A
    /// discovery still running installs nothing.
    func shutDown() {
        for id in runners.keys { stopEvents(id) }
        runners.removeAll()
        epoch += 1
    }
}

/// The result of a discovery with inline lanes (tests).
private final class DiscoveryBox: @unchecked Sendable {
    var value: SensorEngine.Discovery?
}
