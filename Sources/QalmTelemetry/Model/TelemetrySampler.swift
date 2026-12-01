import Foundation
import QalmCore

/// Owns the dashboard's sensor subscriptions and the per-metric models (spec 7.6).
///
/// - Open: the visible page's metrics at `live`, that page's fast metrics at `fast`, the header's
///   metrics at `live`. Changing page swaps all of them in one call.
/// - Covered (occluded for 2 s, handled by the window controller): everything drops to `ambient`.
/// - Frozen (Space): sampling continues, the cards keep what they show; unfreezing catches up.
/// - Closed: every token is cancelled, so the hub is back to its background state at once.
@MainActor public final class TelemetrySampler {
    private let hubProvider: @MainActor () -> any SensorHubProviding
    private let now: @MainActor () -> Date
    private var tokens: [ObservationToken] = []
    private var models: [MetricID: MetricModel] = [:]
    private var plan: Plan?
    /// Client-side trails for vector metrics the hub keeps no history for (spec 5.2). Created when
    /// the metric first appears in a plan, kept until `close()`.
    private var trails: [MetricID: VectorTrail] = [:]

    /// The vector metrics that get a trail, with the range their bytes are scaled to.
    public nonisolated static let trailRanges: [MetricID: ClosedRange<Double>] = [
        "cpu.load.perCore": 0...100, "thermal.soc.sensors": 20...110,
    ]

    /// Called after each batch of readings has been applied to the models (not while frozen).
    public var onTick: (@MainActor () -> Void)?

    public private(set) var isFrozen = false
    public private(set) var isCovered = false
    public private(set) var isOpen = false

    struct Plan: Equatable {
        var live: [MetricID]
        var fast: [MetricID]
        var header: [MetricID]
        /// Received when something else samples them; never places demand (sidebar glances).
        var passive: [MetricID] = []
    }

    public init(hub: @escaping @MainActor () -> any SensorHubProviding, now: @escaping @MainActor () -> Date = { Date() }) {
        hubProvider = hub
        self.now = now
    }

    public var hub: any SensorHubProviding { hubProvider() }

    /// The model for `id`, created from what the hub holds when first asked for. Nil when the hub
    /// has no descriptor (the metric is not in the catalogue).
    public func model(for id: MetricID) -> MetricModel? {
        if let existing = models[id] { return existing }
        guard let descriptor = hub.descriptor(id) else { return nil }
        let model = MetricModel(descriptor: descriptor)
        model.reset(from: hub, now: now())
        models[id] = model
        return model
    }

    // MARK: Subscriptions

    /// Starts or swaps the subscriptions. `visible` is everything on screen (the page, or the
    /// filter's matches); the fast subset is derived from `TelemetryLayout.fastIDs`.
    public func show(visible: [MetricID], header: [MetricID] = TelemetryLayout.headerIDs,
                     passive: [MetricID] = []) {
        let fast = visible.filter { TelemetryLayout.fastIDs.contains($0) }
        let live = visible.filter { !TelemetryLayout.fastIDs.contains($0) }
        let shown = Set(visible).union(header)
        plan = Plan(live: live, fast: fast, header: header.filter { !visible.contains($0) },
                    passive: passive.filter { !shown.contains($0) })
        isOpen = true
        for id in visible where trails[id] == nil {
            if let range = Self.trailRanges[id] { trails[id] = VectorTrail(range: range) }
        }
        resubscribe()
    }

    /// The trail of a vector metric, once its page has been shown in this session.
    public func trail(for id: MetricID) -> VectorTrail? { trails[id] }

    /// Cancels every subscription and forgets the models: the panel is closed.
    public func close() {
        tokens.forEach { $0.cancel() }
        tokens = []
        plan = nil
        isOpen = false
        isFrozen = false
        isCovered = false
        models = [:]
        trails = [:]
    }

    /// Spec 7.6: covered for 2 s drops everything to `ambient`; becoming visible restores `live`.
    public func setCovered(_ covered: Bool) {
        guard covered != isCovered else { return }
        isCovered = covered
        if isOpen { resubscribe() }
        if !covered { refreshAll() }
    }

    /// Space: sampling continues, the display holds still.
    public func setFrozen(_ frozen: Bool) {
        guard frozen != isFrozen else { return }
        isFrozen = frozen
        if !frozen { refreshAll() }
    }

    /// The demand the dashboard is currently asking `id` for, for the inspector's RATE line.
    public func demand(for id: MetricID) -> SampleDemand? {
        guard isOpen, let plan else { return nil }
        if isCovered { return plan.live.contains(id) || plan.fast.contains(id) || plan.header.contains(id) ? .ambient : nil }
        if plan.fast.contains(id) { return .fast }
        if plan.live.contains(id) || plan.header.contains(id) { return .live }
        return nil
    }

    /// Re-reads every known model from the hub (after unfreezing, uncovering or a catalogue change).
    public func refreshAll() {
        let hub = hub
        for model in models.values { model.reset(from: hub, now: now()) }
        onTick?()
    }

    // MARK: Internals

    private func resubscribe() {
        tokens.forEach { $0.cancel() }
        tokens = []
        guard let plan else { return }
        let hub = hub
        if isCovered {
            let all = Set(plan.live + plan.fast + plan.header)
            if !all.isEmpty { tokens.append(subscribe(hub, all, .ambient)) }
            if !plan.passive.isEmpty { tokens.append(subscribe(hub, Set(plan.passive), .passive)) }
            return
        }
        if !plan.live.isEmpty { tokens.append(subscribe(hub, Set(plan.live), .live)) }
        if !plan.fast.isEmpty { tokens.append(subscribe(hub, Set(plan.fast), .fast)) }
        if !plan.header.isEmpty { tokens.append(subscribe(hub, Set(plan.header), .live)) }
        if !plan.passive.isEmpty { tokens.append(subscribe(hub, Set(plan.passive), .passive)) }
    }

    private func subscribe(_ hub: any SensorHubProviding, _ ids: Set<MetricID>, _ demand: SampleDemand) -> ObservationToken {
        hub.subscribe(ids, demand: demand) { [weak self] readings in
            self?.receive(readings)
        }
    }

    private func receive(_ readings: [MetricReading]) {
        guard isOpen else { return }
        // Trails are fed before the frozen check, so freezing does not punch holes in them.
        for reading in readings {
            if let trail = trails[reading.id], case .vector(let values) = reading.value {
                trail.append(values, at: reading.date)
            }
        }
        guard !isFrozen else { return }
        let stamp = now()
        for reading in readings {
            if let model = model(for: reading.id) {
                model.apply(reading, now: stamp)
            }
        }
        onTick?()
    }
}
