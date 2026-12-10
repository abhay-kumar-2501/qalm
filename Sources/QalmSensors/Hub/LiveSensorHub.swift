import Foundation
import QalmCore

/// The live sensor hub (spec 4.1). One of the two public things in this target.
///
/// ```
/// LiveSensorHub (@MainActor)
///   ├─ SensorEngine      probe state and event delivery, on the serial queue "dev.qalm.sensors"
///   │   └─ lanes         every call into a probe, under a hang watchdog: ".probes" (fast reads,
///   │                    listeners), ".slow" (command-line tools), ".discovery"
///   ├─ timers            one DispatchSourceTimer per active tier
///   ├─ HistoryStore      ring buffers
///   ├─ Quarantine        crash-loop breaker for undocumented probes
///   └─ LiveTrackpadForce TrackpadForceProviding (private MultitouchSupport path)
/// ```
///
/// Each probe runs at the highest demand of its live subscribers, capped by its metrics'
/// `maxDemand`; `passive` subscribers receive everything but never start or speed up a timer.
/// A tick samples every probe due in its tier and makes one hop to the main actor with the batch.
///
/// The hub's queue never calls into a probe, so event readings (volume, brightness, the mic)
/// keep flowing while a probe is slow or stuck. A call that does not return within five times
/// its budget (at least 2 s) is given up on: the probe is skipped for the rest of the session (`hungProbes`)
/// and the lane goes on with a fresh thread.
@MainActor public final class LiveSensorHub: SensorHubProviding {
    /// The force stream, installed in `AppContext.force` together with the hub.
    public let force: any TrackpadForceProviding

    // Collaborators
    private let power: any PowerStateProviding
    private let settings: any SettingsStoring
    private let log: Log
    private let factories: [ProbeFactory]
    /// False for the island profile: no ambient background sampling for the dashboard's history.
    private let backgroundHistoryAllowed: Bool
    private let executor: any SensorExecutor
    private let timerScheduler: any SensorTimerScheduling
    private let engine: SensorEngine
    private let sharedQuarantine: SharedQuarantine
    private let wallClock: @Sendable () -> Date

    // Catalogue
    private(set) var options: SensorOptions
    private var generation = 0
    private var descriptors: [MetricID: MetricDescriptor] = [:]
    private var catalogOrder: [MetricDescriptor] = []
    private var probeOfMetric: [MetricID: String] = [:]
    private var metricsOfProbe: [String: [MetricID]] = [:]
    /// What each constructed probe's `discover()` returned; the catalogue is indexed from it.
    private var probeDescriptors: [String: [MetricDescriptor]] = [:]
    private var eventProbes: Set<String> = []
    private var onDemandByID: [MetricID: OnDemandRead] = [:]
    private(set) var quarantine: Quarantine?
    /// Probes found `inflight` at launch and quarantined now, until the feature shows its notice.
    private(set) var pendingQuarantineNotice: [String] = []
    private(set) var isDiscovered = false
    private var isShutDown = false
    /// Probes the watchdog gave up on this session (a call never returned).
    private(set) var hungProbes: Set<String> = []

    // Subscriptions and values
    private struct Subscription {
        let ids: Set<MetricID>
        let demand: SampleDemand
        let onUpdate: @MainActor ([MetricReading]) -> Void
    }
    private var subscriptions: [UInt64: Subscription] = [:]
    private var nextSubscriptionID: UInt64 = 0
    private var latestByID: [MetricID: MetricReading] = [:]
    let historyStore: HistoryStore
    private var catalogObservers: [UInt64: @MainActor () -> Void] = [:]
    private var nextObserverID: UInt64 = 0

    // Scheduling
    private struct TierTimer {
        let interval: TimeInterval
        let probes: [String]
        let timer: any SensorTimer
    }
    private var tierTimers: [SampleDemand: TierTimer] = [:]
    private var runningEvents: Set<String> = []
    private var demotions: [String: Int] = [:]
    private var sampleLog: [(time: Date, count: Int)] = []
    private var tokens: [ObservationToken] = []
    private var backgroundHistoryToken: ObservationToken?

    /// The core set sampled in the background so the dashboard opens with 10 minutes of context
    /// (spec 4.3), at `backgroundHistoryDemand`.
    nonisolated static let backgroundHistoryMetrics: Set<MetricID> = [
        "cpu.load.total", "cpu.load.pCluster", "cpu.load.eCluster", "gpu.utilization",
        "memory.pressure", "memory.used", "memory.swapUsed",
        "battery.percent", "battery.power", "power.systemLoad", "thermal.battery", "thermal.soc.max",
        "network.down", "network.up", "storage.read", "storage.write", "display.brightness",
    ]

    /// Background history runs at the slow tier (once a minute), so an idle Mac with nothing
    /// open costs almost nothing. The dashboard and the readouts subscribe at their own,
    /// faster demand while they are visible, and every reading they cause lands in the history.
    nonisolated static let backgroundHistoryDemand: SampleDemand = .slow

    /// The shell's initializer: the real probes, the hub on the "dev.qalm.sensors" queue and its
    /// lanes, the quarantine file in `directory` (pass `context.settingsDirectory`), next to
    /// `settings.json`.
    public convenience init(power: any PowerStateProviding, settings: any SettingsStoring, log: Log,
                            directory: URL) {
        self.init(power: power, settings: settings, log: log, directory: directory, profile: .full)
    }

    /// The shell's initializer with a profile. `.island` loads only the probes the Island reads, never
    /// samples background history (whatever `telemetry.keepHistory` says) and has no trackpad force.
    public convenience init(power: any PowerStateProviding, settings: any SettingsStoring, log: Log,
                            directory: URL, profile: SensorProfile) {
        let queue = DispatchQueue(label: "dev.qalm.sensors", qos: .utility)
        self.init(power: power, settings: settings, log: log,
                  factories: ProbeRegistry.all,
                  executor: SerialQueueExecutor(queue: queue),
                  slowLane: WatchdogLane(label: "dev.qalm.sensors.slow"),
                  probeLane: WatchdogLane(label: "dev.qalm.sensors.probes"),
                  discoveryLane: WatchdogLane(label: "dev.qalm.sensors.discovery"),
                  timers: DispatchTimerScheduler(queue: queue),
                  quarantine: { Quarantine(directory: directory) },
                  force: nil, hardware: HardwareChangeMonitor(), profile: profile)
    }

    /// `executor` is the hub's queue (and the timers' queue). The lanes default to it, so tests
    /// with an inline executor run everything in place.
    init(power: any PowerStateProviding, settings: any SettingsStoring, log: Log,
         factories: [ProbeFactory], executor: any SensorExecutor, slowLane: (any SensorExecutor)? = nil,
         probeLane: (any SensorExecutor)? = nil, discoveryLane: (any SensorExecutor)? = nil,
         hangFloor: TimeInterval = SensorEngine.defaultHangFloor,
         timers: any SensorTimerScheduling,
         quarantine: @escaping @Sendable () -> Quarantine?,
         clock: @escaping SensorClock = monotonicClock,
         now: @escaping @Sendable () -> Date = { Date() },
         osMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
         force: (any TrackpadForceProviding)?,
         hardware: any HardwareChangeObserving = NoHardwareChanges(),
         profile: SensorProfile = .full) {
        self.backgroundHistoryAllowed = profile == .full
        self.power = power
        self.settings = settings
        self.log = log
        self.factories = ProbeRegistry.filter(factories, for: profile)
        self.executor = executor
        self.timerScheduler = timers
        let lanes = SensorEngine.Lanes(hub: executor, probes: probeLane ?? executor, slow: slowLane ?? executor,
                                       discovery: discoveryLane ?? executor)
        self.engine = SensorEngine(clock: clock, log: log, osMajor: osMajor, lanes: lanes, hangFloor: hangFloor)
        let shared = SharedQuarantine(quarantine)
        self.sharedQuarantine = shared
        self.wallClock = now
        self.historyStore = HistoryStore(start: now(), now: now)
        self.options = Self.readOptions(settings)
        if let force {
            self.force = force
        } else if profile == .island {
            self.force = NoTrackpadForce()
        } else {
            self.force = LiveTrackpadForce(enabled: Self.readOptions(settings).undocumented, quarantine: { shared.get() })
        }

        tokens.append(power.observe { [weak self] in self?.recompute() })
        for key: SettingKey<Bool> in [.sensorsUndocumented, .sensorsShowWiFiName, .sensorsAllBluetoothDevices] {
            tokens.append(settings.observe(key) { [weak self] _ in self?.optionsChanged() })
        }
        tokens.append(settings.observe(.telemetryKeepHistory) { [weak self] _ in
            self?.updateBackgroundHistory()
        })
        // A display or camera connected after launch: discover the display or camera probes
        // again, keeping every other probe running and the values and history still there.
        tokens.append(hardware.observe { [weak self] changes in self?.rediscover(changes) })
        let engine = self.engine
        executor.run {
            engine.onHung = { id in onMain { [weak self] in self?.hungProbes.insert(id) } }
        }
        rebuild()
        updateBackgroundHistory()
    }

    private static func readOptions(_ settings: any SettingsStoring) -> SensorOptions {
        SensorOptions(undocumented: settings.get(.sensorsUndocumented),
                      showWiFiName: settings.get(.sensorsShowWiFiName),
                      allBluetoothDevices: settings.get(.sensorsAllBluetoothDevices))
    }

    // MARK: SensorHubProviding

    public var catalog: [MetricDescriptor] { catalogOrder }
    public func descriptor(_ id: MetricID) -> MetricDescriptor? { descriptors[id] }
    public func latest(_ id: MetricID) -> MetricReading? { latestByID[id] }

    /// Oldest first, the last 10 minutes. Elements of a vector metric are `"<id>[<n>]"`.
    public func history(_ id: MetricID) -> [MetricSample] { historyStore.history(id) }

    public func subscribe(_ ids: Set<MetricID>, demand: SampleDemand,
                          _ onUpdate: @escaping @MainActor ([MetricReading]) -> Void) -> ObservationToken {
        nextSubscriptionID += 1
        let key = nextSubscriptionID
        subscriptions[key] = Subscription(ids: ids, demand: demand, onUpdate: onUpdate)
        recompute()
        if demand != .passive { primeValues(for: ids) }
        return ObservationToken { [weak self] in
            onMain { self?.unsubscribe(key) }
        }
    }

    public func snapshot(_ categories: Set<MetricCategory>) async -> [MetricReading] {
        let ids = catalogOrder.filter { categories.contains($0.category) }.map(\.id)
        let probes = orderedProbes(for: Set(ids))
        let generation = self.generation
        let tick = await sampleBoth(probes)
        deliver(tick, generation: generation)
        return ids.compactMap { latestByID[$0] }
    }

    public func onDemandRead(_ id: MetricID) -> OnDemandRead? { onDemandByID[id] }

    /// Scheduled probes are read once on the hub's queue, ignoring `minimumInterval`; `.load`
    /// probes run their slow read on a utility queue so the timers never wait for it.
    public func refresh(_ ids: Set<MetricID>) async -> [MetricReading] {
        guard isDiscovered, !isShutDown else { return [] }
        let known = ids.filter { descriptors[$0] != nil && onDemandByID[$0] != .recorded }
        guard !known.isEmpty else { return [] }
        let loadProbes = orderedProbes(for: known.filter { onDemandByID[$0] == .load })
        let scheduled = orderedProbes(for: known.filter { onDemandByID[$0] != .load })
            .filter { !loadProbes.contains($0) }
        let engine = self.engine
        let executor = self.executor
        let generation = self.generation
        if !scheduled.isEmpty {
            let tick = await sampleBoth(scheduled, fresh: true)
            deliver(tick, generation: generation)
        }
        for probeID in loadProbes {
            let accepted: [MetricReading] = await withCheckedContinuation { continuation in
                executor.run {
                    guard let probe = engine.probeForRequest(probeID) else { return continuation.resume(returning: []) }
                    DispatchQueue.global(qos: .utility).async {
                        let raw = probe.readOnDemand()
                        executor.run { continuation.resume(returning: engine.acceptOnDemand(probeID, raw)) }
                    }
                }
            }
            deliver(SensorEngine.Tick(readings: accepted), generation: generation)
        }
        guard generation == self.generation else { return [] }
        return known.sorted().compactMap { latestByID[$0] }
    }

    /// Read on a utility queue and handed back; the hub keeps nothing of it.
    public func reveal(_ id: MetricID) async -> MetricReading? {
        guard onDemandByID[id] == .reveal, let probeID = probeOfMetric[id], !isShutDown else { return nil }
        let engine = self.engine
        return await withCheckedContinuation { continuation in
            executor.run {
                guard let probe = engine.probeForRequest(probeID) else { return continuation.resume(returning: nil) }
                DispatchQueue.global(qos: .userInitiated).async {
                    let reading = probe.reveal(id)
                    continuation.resume(returning: reading?.id == id ? reading : nil)
                }
            }
        }
    }

    public func record(_ readings: [MetricReading]) {
        let accepted = readings.filter { onDemandByID[$0.id] == .recorded && descriptors[$0.id] != nil }
        guard !accepted.isEmpty else { return }
        deliver(SensorEngine.Tick(readings: accepted), generation: generation)
    }

    public func observeCatalog(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        nextObserverID += 1
        let key = nextObserverID
        catalogObservers[key] = onChange
        return ObservationToken { [weak self] in
            onMain { self?.catalogObservers.removeValue(forKey: key) }
        }
    }

    public var load: SensorLoad {
        let cutoff = wallClock().addingTimeInterval(-60)
        let recent = sampleLog.filter { $0.time >= cutoff }.reduce(0) { $0 + $1.count }
        let running = Set(tierTimers.values.flatMap(\.probes)).union(runningEvents)
        return SensorLoad(timedTiers: Set(tierTimers.keys), runningProbes: running.count, timers: tierTimers.count,
                          samplesPerSecond: Double(recent) / 60,
                          forceSubscribers: (force as? LiveTrackpadForce)?.subscriberCount ?? 0,
                          privateSymbolLoads: PrivateSymbol.loads)
    }

    /// Stops every timer, listener and force subscription (Quit, or sensors switched off).
    public func shutDown() {
        guard !isShutDown else { return }
        isShutDown = true
        tokens.forEach { $0.cancel() }
        tokens = []
        backgroundHistoryToken?.cancel()
        backgroundHistoryToken = nil
        teardownProbes()
        subscriptions.removeAll()
        (force as? LiveTrackpadForce)?.stopAll()
    }

    // MARK: For the Sensors pane and tests

    /// Factories of every probe this hub knows, constructed or not.
    var probeFactories: [ProbeFactory] { factories }

    /// The probe that produces a metric, if it is in the catalogue.
    func probe(of id: MetricID) -> String? { probeOfMetric[id] }

    /// "Try again" in Settings > Sensors: clears the probe's quarantine entry and rebuilds.
    func retry(_ probeID: String) {
        quarantine?.reset(probeID)
        rebuild()
    }

    /// The feature took the pending quarantine notice.
    func consumeQuarantineNotice() -> [String] {
        defer { pendingQuarantineNotice = [] }
        return pendingQuarantineNotice
    }

    /// Ticks of each tier, for tests and Diagnostics.
    var timerIntervals: [SampleDemand: TimeInterval] { tierTimers.mapValues(\.interval) }
    var eventListeners: Set<String> { runningEvents }

    // MARK: Catalogue

    private func optionsChanged() {
        let next = Self.readOptions(settings)
        guard next != options else { return }
        options = next
        (force as? LiveTrackpadForce)?.setEnabled(next.undocumented)
        rebuild()
    }

    /// The metric-ID prefix of the probes a hardware change can affect.
    nonisolated static func metricPrefix(_ change: HardwareChange) -> String {
        switch change {
        case .displays: "display."
        case .cameras: "camera."
        }
    }

    /// Hardware appeared, went away or was reconfigured (a wake, the Dock and a resolution change
    /// post the display notice too): discovers again only the probes whose metrics belong to
    /// that hardware. Every other probe keeps running untouched, and the values and history of
    /// metrics that remain are kept.
    func rediscover(_ changes: Set<HardwareChange> = Set(HardwareChange.allCases)) {
        guard !isShutDown else { return }
        guard isDiscovered else {   // a full discovery is on its way: let it see the new hardware
            rebuild(keepValues: true)
            return
        }
        let prefixes = changes.map(Self.metricPrefix)
        let affected = factories.filter { factory in
            (factory.metricIDs + (metricsOfProbe[factory.id] ?? [])).contains { id in
                prefixes.contains { id.rawValue.hasPrefix($0) }
            }
        }
        guard !affected.isEmpty else { return }
        let generation = self.generation
        let engine = self.engine
        let options = self.options
        let shared = self.sharedQuarantine
        let ids = Set(affected.map(\.id))
        executor.run {
            engine.rediscover(affected, options: options, quarantine: shared.get()) { discovery in
                onMain { [weak self] in self?.applyPartial(discovery, probes: ids, generation: generation) }
            }
        }
    }

    /// Drops every probe and discovers again (start, an option changed, "Try again").
    private func rebuild(keepValues: Bool = false) {
        guard !isShutDown else { return }
        teardownProbes(keepValues: keepValues)
        generation += 1
        let generation = self.generation
        let engine = self.engine
        let factories = self.factories
        let options = self.options
        let shared = self.sharedQuarantine
        executor.run {
            let quarantine = shared.get()
            engine.discover(factories, options: options, quarantine: quarantine) { discovery in
                onMain { [weak self] in self?.apply(discovery, quarantine: quarantine, generation: generation) }
            }
        }
    }

    private func apply(_ discovery: SensorEngine.Discovery, quarantine: Quarantine?, generation: Int) {
        guard generation == self.generation, !isShutDown else { return }
        if self.quarantine == nil, let quarantine {
            self.quarantine = quarantine
            pendingQuarantineNotice = quarantine.newlyQuarantined
        }
        probeDescriptors = discovery.descriptors
        hungProbes.formUnion(discovery.hung)   // a hung probe stays skipped for the whole session
        eventProbes = discovery.eventProbes
        onDemandByID = discovery.onDemand
        indexCatalog()
        isDiscovered = true
        finishDiscovery(discovery, generation: generation, catalogChanged: true)
    }

    /// Merges the rediscovery of `probes` into the catalogue; every other probe is untouched.
    private func applyPartial(_ discovery: SensorEngine.Discovery, probes: Set<String>, generation: Int) {
        guard generation == self.generation, !isShutDown, isDiscovered else { return }
        let before = catalogSignature
        for probe in probes {
            for d in probeDescriptors.removeValue(forKey: probe) ?? [] { onDemandByID[d.id] = nil }
            demotions[probe] = nil
        }
        probeDescriptors.merge(discovery.descriptors) { $1 }
        hungProbes.formUnion(discovery.hung)   // never forgotten: the engine won't remake them
        eventProbes.subtract(probes)
        eventProbes.formUnion(discovery.eventProbes)
        onDemandByID.merge(discovery.onDemand) { $1 }
        // The engine stopped the old probes' listeners; recompute starts the new ones.
        runningEvents.subtract(probes)
        indexCatalog()
        finishDiscovery(discovery, generation: generation, catalogChanged: catalogSignature != before)
    }

    /// Indexes `probeDescriptors` in factory order; a metric belongs to the first probe declaring it.
    private func indexCatalog() {
        descriptors.removeAll()
        probeOfMetric.removeAll()
        metricsOfProbe.removeAll()
        var order: [MetricDescriptor] = []
        for factory in factories {
            for d in probeDescriptors[factory.id] ?? [] where descriptors[d.id] == nil {
                order.append(d)
                descriptors[d.id] = d
                probeOfMetric[d.id] = factory.id
                metricsOfProbe[factory.id, default: []].append(d.id)
            }
        }
        catalogOrder = order
    }

    /// What catalogue observers can see: a rediscovery that changes none of it tells nobody.
    private var catalogSignature: [String] {
        catalogOrder.map { "\($0.id.rawValue)|\($0.title)|\(probeOfMetric[$0.id] ?? "")" }
    }

    private func finishDiscovery(_ discovery: SensorEngine.Discovery, generation: Int, catalogChanged: Bool) {
        // After a rediscovery, values of metrics that went away (an unplugged display) go too.
        latestByID = latestByID.filter { descriptors[$0.key] != nil }
        historyStore.retain(Set(descriptors.keys))
        if !discovery.failedSelfTest.isEmpty {
            pendingQuarantineNotice += discovery.failedSelfTest
        }
        deliver(SensorEngine.Tick(readings: discovery.initial), generation: generation)
        recompute()
        // Every live subscription gets values for metrics it asked for before discovery finished.
        let wanted = subscriptions.values.filter { $0.demand != .passive }.flatMap(\.ids)
        primeValues(for: Set(wanted))
        if catalogChanged { catalogObservers.values.forEach { $0() } }
    }

    private func teardownProbes(keepValues: Bool = false) {
        for (_, t) in tierTimers { t.timer.cancel() }
        tierTimers.removeAll()
        runningEvents.removeAll()
        let engine = self.engine
        executor.run { engine.shutDown() }
        let hadCatalog = !catalogOrder.isEmpty
        probeDescriptors.removeAll()
        descriptors.removeAll()
        catalogOrder.removeAll()
        probeOfMetric.removeAll()
        metricsOfProbe.removeAll()
        eventProbes.removeAll()
        onDemandByID.removeAll()
        demotions.removeAll()
        isDiscovered = false
        guard !keepValues else { return }   // the catalogue observers hear from apply()
        latestByID.removeAll()
        historyStore.removeAll()
        if hadCatalog { catalogObservers.values.forEach { $0() } }
    }

    // MARK: Scheduling

    private func unsubscribe(_ key: UInt64) {
        guard subscriptions.removeValue(forKey: key) != nil else { return }
        recompute()
    }

    private func updateBackgroundHistory() {
        let on = backgroundHistoryAllowed && settings.get(.telemetryKeepHistory)
        if on, backgroundHistoryToken == nil, !isShutDown {
            backgroundHistoryToken = subscribe(Self.backgroundHistoryMetrics, demand: Self.backgroundHistoryDemand) { _ in }
        } else if !on, let token = backgroundHistoryToken {
            backgroundHistoryToken = nil
            token.cancel()
        }
    }

    /// Probes in catalogue order for a set of metrics.
    private func orderedProbes(for ids: Set<MetricID>) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        for d in catalogOrder where ids.contains(d.id) {
            if let p = probeOfMetric[d.id], seen.insert(p).inserted { out.append(p) }
        }
        return out
    }

    /// Recomputes each probe's tier, the tier timers and the event listeners from the live
    /// subscriptions, the power conditions and the demotions (spec 4.1).
    func recompute() {
        guard !isShutDown, isDiscovered else { return }
        let conditions = PowerConditions(power)
        var demands: [String: [(demand: SampleDemand, maxDemand: SampleDemand)]] = [:]
        var listened: Set<String> = []
        for sub in subscriptions.values {
            for id in sub.ids {
                guard let probe = probeOfMetric[id], let d = descriptors[id] else { continue }
                demands[probe, default: []].append((sub.demand, d.maxDemand))
                listened.insert(probe)
            }
        }
        var members: [SampleDemand: [String]] = [:]
        for probe in orderedProbes(for: Set(subscriptions.values.flatMap(\.ids))) {
            guard let list = demands[probe],
                  let tier = TierPolicy.effectiveDemand(subscriberDemands: list, demotions: demotions[probe] ?? 0),
                  tier.isTimed else { continue }
            members[tier, default: []].append(probe)
        }
        for tier in [SampleDemand.slow, .ambient, .live, .fast] {
            let probes = members[tier] ?? []
            let interval = probes.isEmpty ? nil : TierPolicy.interval(tier, conditions)
            let current = tierTimers[tier]
            if let interval {
                if let current, current.interval == interval, current.probes == probes { continue }
                current?.timer.cancel()
                tierTimers[tier] = TierTimer(interval: interval, probes: probes,
                                             timer: makeTimer(tier, interval: interval, probes: probes))
            } else if let current {
                current.timer.cancel()
                tierTimers[tier] = nil
            }
        }
        // Event listeners: installed while anyone (passive included) listens; they start no timer.
        let wantedEvents = listened.intersection(eventProbes)
        let engine = self.engine
        for probe in runningEvents.subtracting(wantedEvents) {
            executor.run { engine.stopEvents(probe) }
        }
        for probe in wantedEvents.subtracting(runningEvents) {
            let generation = self.generation
            let executor = self.executor
            let emit: @Sendable ([MetricReading]) -> Void = { [weak self] readings in
                executor.run {
                    let accepted = engine.ingestEvent(probe, readings)
                    guard !accepted.isEmpty else { return }
                    onMain { self?.deliver(SensorEngine.Tick(readings: accepted), generation: generation) }
                }
            }
            executor.run { engine.startEvents(probe, emit) }
        }
        runningEvents = wantedEvents
    }

    private func makeTimer(_ tier: SampleDemand, interval: TimeInterval, probes: [String]) -> any SensorTimer {
        let engine = self.engine
        let generation = self.generation
        return timerScheduler.repeating(interval: interval, leeway: TierPolicy.leeway(tier, interval: interval)) { [weak self] in
            Self.sampleLanes(probes, engine: engine, each: { tick in
                onMain { self?.deliver(tick, generation: generation) }
            })
        }
    }

    /// One read of the probes behind `ids` that have no value yet, so a new subscriber does not
    /// wait a whole tier for its first value. This is a one-off read, not a timer.
    private func primeValues(for ids: Set<MetricID>) {
        guard isDiscovered, !isShutDown else { return }
        let missing = ids.filter { latestByID[$0] == nil && descriptors[$0] != nil }
        guard !missing.isEmpty else { return }
        let probes = orderedProbes(for: missing)
        let engine = self.engine
        let generation = self.generation
        executor.run {
            Self.sampleLanes(probes, engine: engine, each: { tick in
                onMain { [weak self] in self?.deliver(tick, generation: generation) }
            })
        }
    }

    // MARK: Lanes

    /// Samples `probes` on their lanes; resumes with every reading merged once all reads are
    /// back (or given up on). The hub's queue is free meanwhile.
    private func sampleBoth(_ probes: [String], fresh: Bool = false) async -> SensorEngine.Tick {
        let engine = self.engine
        return await withCheckedContinuation { continuation in
            engine.lanes.hub.run {
                Self.sampleLanes(probes, fresh: fresh, engine: engine,
                                 each: { _ in }, done: { continuation.resume(returning: $0) })
            }
        }
    }

    /// Runs on the hub's queue. Hands each due probe's read to its lane (fast reads to the probe
    /// lane, command-line tools to the slow lane); each result comes back to the hub's queue for
    /// the engine's checks. `each` gets the fast reads as one tick once they are all back, then
    /// one tick per slow read; `done` gets everything merged. A read the watchdog gives up on
    /// counts as back, with its values marked stale.
    nonisolated static func sampleLanes(_ probes: [String], fresh: Bool = false, engine: SensorEngine,
                                        each: @escaping @Sendable (SensorEngine.Tick) -> Void,
                                        done: (@Sendable (SensorEngine.Tick) -> Void)? = nil) {
        let reads = engine.beginReads(probes, fresh: fresh)
        guard !reads.isEmpty else {
            done?(SensorEngine.Tick())
            return
        }
        let lanes = engine.lanes
        let fast = reads.filter { !$0.isSlow }
        let all = SlowBatch(remaining: reads.count, merged: SensorEngine.Tick())
        let fastBatch = SlowBatch(remaining: fast.count, merged: SensorEngine.Tick())
        for read in reads {
            // On the hub's queue, once per read: its result, or the watchdog giving up on it.
            let settle: @Sendable (SensorEngine.Tick?) -> Void = { tick in
                guard let tick else { return }   // already settled the other way
                if read.isSlow {
                    each(tick)
                } else if let merged = fastBatch.add(tick) {
                    each(merged)
                }
                if let merged = all.add(tick) { done?(merged) }
            }
            let lane = read.isSlow ? lanes.slow : lanes.probes
            lane.run(limit: read.limit, {
                let (raw, elapsed) = read.read()
                lanes.hub.run { settle(engine.finish(read, raw: raw, elapsed: elapsed)) }
            }, hung: {
                lanes.hub.run { settle(engine.abandon(read)) }
            })
        }
    }

    // MARK: Delivery

    /// Stores a tick's readings and hands each subscriber the part it asked for, once.
    private func deliver(_ tick: SensorEngine.Tick, generation: Int) {
        guard generation == self.generation, !isShutDown else { return }
        var batch: [MetricReading] = []
        for reading in tick.readings {
            guard let d = descriptors[reading.id] else { continue }
            latestByID[reading.id] = reading
            historyStore.record(reading, descriptor: d)
            batch.append(reading)
        }
        for id in tick.stale {
            guard let last = latestByID[id], last.quality != .stale else { continue }
            let stale = MetricReading(id: id, value: last.value, date: last.date, quality: .stale)
            latestByID[id] = stale
            batch.append(stale)
        }
        if tick.sampledProbes > 0 || !tick.readings.isEmpty {
            let now = wallClock()
            sampleLog.append((now, tick.readings.count))
            let cutoff = now.addingTimeInterval(-60)
            if let first = sampleLog.first, first.time < cutoff { sampleLog.removeAll { $0.time < cutoff } }
        }
        if !tick.demoted.isEmpty {
            for (probe, count) in tick.demoted { demotions[probe] = count }
            recompute()
        }
        guard !batch.isEmpty else { return }
        for key in subscriptions.keys.sorted() {
            guard let sub = subscriptions[key] else { continue }
            let part = batch.filter { sub.ids.contains($0.id) }
            if !part.isEmpty { sub.onUpdate(part) }
        }
    }
}

/// The reads of one `sampleLanes` call still out. Touched only on the hub's queue.
private final class SlowBatch: @unchecked Sendable {
    private var remaining: Int
    private var merged: SensorEngine.Tick

    init(remaining: Int, merged: SensorEngine.Tick) {
        self.remaining = remaining
        self.merged = merged
    }

    /// Adds one finished read; returns the merged tick when it was the last one.
    func add(_ tick: SensorEngine.Tick) -> SensorEngine.Tick? {
        merged.merge(tick)
        remaining -= 1
        return remaining == 0 ? merged : nil
    }
}
