import Foundation

/// A scriptable `SensorHubProviding` for tests and for building features before the live hub
/// exists (spec 15: everyone but A works against Core's fakes until day 5).
///
/// It has no timers: nothing arrives unless the test calls `publish`. `publish` delivers to every
/// live subscription that asked for one of the readings' IDs, whatever its demand (including
/// `.passive`), batched per subscription like a real tick. `activeDemand(for:)` and `load` show
/// what a real hub would be asked to run, so tests can assert "no timer above ambient" and so on.
@MainActor public final class FakeSensorHub: SensorHubProviding {
    public struct Subscription: Sendable, Equatable {
        public let ids: Set<MetricID>
        public let demand: SampleDemand
    }

    private struct Live {
        let ids: Set<MetricID>
        let demand: SampleDemand
        let onUpdate: @MainActor ([MetricReading]) -> Void
    }

    public var catalog: [MetricDescriptor] {
        didSet { catalogObservers.all.forEach { $0() } }
    }
    private var latestByID: [MetricID: MetricReading] = [:]
    private var historyByID: [MetricID: [MetricSample]] = [:]
    private var subscriptions: [UInt64: Live] = [:]
    private var nextID: UInt64 = 0
    private let catalogObservers = ObserverList<() -> Void>()
    /// Number of `snapshot` calls (export and `read_telemetry` should call it once per request).
    public private(set) var snapshotCount = 0
    /// Delivered batches, oldest first, for assertions.
    public private(set) var publishedBatches: [[MetricReading]] = []

    public init(catalog: [MetricDescriptor] = []) {
        self.catalog = catalog
    }

    /// A descriptor with sensible defaults for tests: category from `MetricTaxonomy` when the ID
    /// is a known leaf (otherwise `.system`), public source, `fast` max demand, history kept.
    public nonisolated static func descriptor(_ id: MetricID, unit: MetricUnit = .none, title: String? = nil,
                                  range: ClosedRange<Double>? = nil,
                                  warnAbove: Double? = nil, criticalAbove: Double? = nil,
                                  warnBelow: Double? = nil, criticalBelow: Double? = nil,
                                  maxDemand: SampleDemand = .fast, keepsHistory: Bool = true,
                                  isIdentifying: Bool = false) -> MetricDescriptor {
        MetricDescriptor(id: id, category: MetricTaxonomy.leaf(id)?.category ?? .system,
                         title: title ?? id.rawValue, shortLabel: String(id.rawValue.prefix(4)).uppercased(),
                         unit: unit, source: .publicAPI("FakeSensorHub"), maxDemand: maxDemand, range: range,
                         warnAbove: warnAbove, criticalAbove: criticalAbove,
                         warnBelow: warnBelow, criticalBelow: criticalBelow,
                         fractionDigits: 1, keepsHistory: keepsHistory, isIdentifying: isIdentifying)
    }

    // MARK: Scripting

    /// Stores the readings as latest (numbers, and each element of a vector, are appended to
    /// history when the descriptor keeps history, or when there is no descriptor) and delivers
    /// them to matching subscribers.
    public func publish(_ readings: [MetricReading]) {
        guard !readings.isEmpty else { return }
        for reading in readings {
            latestByID[reading.id] = reading
            let keeps = descriptor(reading.id)?.keepsHistory ?? true
            guard keeps else { continue }
            switch reading.value {
            case .number(let value):
                historyByID[reading.id, default: []].append(MetricSample(date: reading.date, value: value))
            case .vector(let values):
                for (index, value) in values.enumerated() {
                    historyByID[MetricHistory.elementID(reading.id, index), default: []]
                        .append(MetricSample(date: reading.date, value: value))
                }
            case .text, .flag:
                break
            }
        }
        publishedBatches.append(readings)
        for key in subscriptions.keys.sorted() {
            guard let sub = subscriptions[key] else { continue }
            let batch = readings.filter { sub.ids.contains($0.id) }
            if !batch.isEmpty { sub.onUpdate(batch) }
        }
    }

    /// Convenience: one reading with `.measured` quality, dated now.
    public func publish(_ id: MetricID, _ value: MetricValue, date: Date = Date()) {
        publish([MetricReading(id: id, value: value, date: date)])
    }

    public func setHistory(_ id: MetricID, _ samples: [MetricSample]) {
        historyByID[id] = samples
    }

    /// Live subscriptions, in the order they were made.
    public var activeSubscriptions: [Subscription] {
        subscriptions.keys.sorted().compactMap { subscriptions[$0].map { Subscription(ids: $0.ids, demand: $0.demand) } }
    }

    /// The demand a real hub would run `id` at: the highest live demand, capped by the
    /// descriptor's `maxDemand`. `nil` when nobody subscribes.
    public func activeDemand(for id: MetricID) -> SampleDemand? {
        let demands = subscriptions.values.filter { $0.ids.contains(id) }.map(\.demand)
        guard let top = demands.max() else { return nil }
        if let cap = descriptor(id)?.maxDemand { return min(top, cap) }
        return top
    }

    // MARK: SensorHubProviding

    public func descriptor(_ id: MetricID) -> MetricDescriptor? { catalog.first { $0.id == id } }
    public func latest(_ id: MetricID) -> MetricReading? { latestByID[id] }
    public func history(_ id: MetricID) -> [MetricSample] { historyByID[id] ?? [] }

    public func subscribe(_ ids: Set<MetricID>, demand: SampleDemand,
                          _ onUpdate: @escaping @MainActor ([MetricReading]) -> Void) -> ObservationToken {
        nextID += 1
        let key = nextID
        subscriptions[key] = Live(ids: ids, demand: demand, onUpdate: onUpdate)
        return ObservationToken { [weak self] in
            performOnMain { self?.subscriptions.removeValue(forKey: key) }
        }
    }

    public func snapshot(_ categories: Set<MetricCategory>) async -> [MetricReading] {
        snapshotCount += 1
        return catalog.filter { categories.contains($0.category) }.compactMap { latestByID[$0.id] }
    }

    public func observeCatalog(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        catalogObservers.add(onChange)
    }

    // MARK: On-demand reads

    /// How each scripted metric is read on request (`onDemandRead`).
    public var onDemand: [MetricID: OnDemandRead] = [:]
    /// What `refresh` reads for a metric; metrics without an entry return their latest value.
    public var refreshValues: [MetricID: MetricReading] = [:]
    /// What `reveal` returns; nil for metrics not listed or not `.reveal`.
    public var revealValues: [MetricID: MetricReading] = [:]
    /// Every `refresh` request, oldest first.
    public private(set) var refreshRequests: [Set<MetricID>] = []
    /// Every `reveal` request, oldest first.
    public private(set) var revealRequests: [MetricID] = []
    /// Readings `record` accepted, oldest first.
    public private(set) var recorded: [MetricReading] = []

    public func onDemandRead(_ id: MetricID) -> OnDemandRead? { onDemand[id] }

    public func refresh(_ ids: Set<MetricID>) async -> [MetricReading] {
        refreshRequests.append(ids)
        let readings = catalog.filter { ids.contains($0.id) }.compactMap { refreshValues[$0.id] ?? latestByID[$0.id] }
        publish(readings)
        return readings
    }

    public func reveal(_ id: MetricID) async -> MetricReading? {
        revealRequests.append(id)
        guard onDemand[id] == .reveal else { return nil }
        return revealValues[id]
    }

    public func record(_ readings: [MetricReading]) {
        let accepted = readings.filter { onDemand[$0.id] == .recorded && descriptor($0.id) != nil }
        recorded += accepted
        publish(accepted)
    }

    /// Timed tiers a real hub would run for the live subscriptions (passive and event start none).
    public var load: SensorLoad {
        var tiers = Set<SampleDemand>()
        for id in Set(subscriptions.values.flatMap(\.ids)) {
            if let demand = activeDemand(for: id), demand.isTimed { tiers.insert(demand) }
        }
        return SensorLoad(timedTiers: tiers, runningProbes: 0, timers: tiers.count)
    }
}

/// A scriptable force stream: `emit` delivers a frame to every live `start` token.
@MainActor public final class FakeTrackpadForce: TrackpadForceProviding {
    public var isAvailable: Bool
    public var deviceFamilyID: Int?
    public var surface: TrackpadSurface?
    private let observers = ObserverList<(ForceFrame) -> Void>()

    public init(isAvailable: Bool = true, deviceFamilyID: Int? = nil, surface: TrackpadSurface? = nil) {
        self.isAvailable = isAvailable
        self.deviceFamilyID = deviceFamilyID
        self.surface = surface
    }

    /// Number of live `start` tokens (the scale must hold one only while its panel is open).
    public var subscriberCount: Int { observers.count }

    public func emit(_ frame: ForceFrame) {
        observers.all.forEach { $0(frame) }
    }

    /// Emits a frame built from `touches`, as the contact path would: grams is their summed
    /// pressure and `contacts` their count.
    public func emit(touches: [ForceContact], timestamp: TimeInterval, fullScale: Double = 500) {
        let sum = touches.reduce(0) { $0 + $1.pressure }
        emit(ForceFrame(grams: sum, normalized: min(max(sum / fullScale, 0), 1), contacts: touches.count,
                        timestamp: timestamp, touches: touches))
    }

    public func start(_ onFrame: @escaping @MainActor (ForceFrame) -> Void) -> ObservationToken {
        guard isAvailable else { return ObservationToken {} }
        return observers.add(onFrame)
    }
}
