import Foundation
import QalmCore

/// Owns the dashboard's sensor subscriptions and the per-metric models (spec 7.6).
///
/// - Open: the visible page's metrics at `live`, that page's fast metrics at `fast`, the header's
///   metrics at `live`. Changing page swaps all of them in one call.
/// - Covered (occluded for 2 s, handled by the window controller): timed metrics drop to `ambient`;
///   event-driven leaves (audio volume, mute and so on) stay at `event`, which costs nothing while
///   nothing changes.
/// - Brightness: while uncovered, the cheap `display.brightnessEvents` watch also feeds
///   `display.brightness` and `display.nits`, so a key press shows within a fraction of a second.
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

    /// The change watch that mirrors into the brightness and luminance leaves.
    static let brightnessEvents: MetricID = "display.brightnessEvents"
    static let brightnessMirror: [MetricID] = ["display.brightness", "display.nits"]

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
        if isCovered {
            guard plan.live.contains(id) || plan.fast.contains(id) || plan.header.contains(id) else { return nil }
            if id == Self.brightnessEvents { return nil }   // the watch is released while covered
            return isEventDriven(id) ? .event : .ambient
        }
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
            // The brightness watch polls internally at 5 Hz while listened to, so it is not kept.
            let events = all.filter { isEventDriven($0) && $0 != Self.brightnessEvents }
            let timed = all.subtracting(events).subtracting([Self.brightnessEvents])
            if !timed.isEmpty { tokens.append(subscribe(hub, timed, .ambient)) }
            if !events.isEmpty { tokens.append(subscribe(hub, events, .event)) }
            if !plan.passive.isEmpty { tokens.append(subscribe(hub, Set(plan.passive), .passive)) }
            return
        }
        if !plan.live.isEmpty { tokens.append(subscribe(hub, Set(plan.live), .live)) }
        if !plan.fast.isEmpty { tokens.append(subscribe(hub, Set(plan.fast), .fast)) }
        if !plan.header.isEmpty { tokens.append(subscribe(hub, Set(plan.header), .live)) }
        if !plan.passive.isEmpty { tokens.append(subscribe(hub, Set(plan.passive), .passive)) }
        let shown = Set(plan.live + plan.fast + plan.header)
        // The Display page lists the watch itself; add it only when it is not already subscribed.
        if shown.contains("display.brightness"), !shown.contains(Self.brightnessEvents),
           hub.descriptor(Self.brightnessEvents) != nil {
            tokens.append(subscribe(hub, [Self.brightnessEvents], .event))
        }
    }

    /// Leaves the probe refreshes only when something changes: no timer, so no reason to slow them down.
    private func isEventDriven(_ id: MetricID) -> Bool {
        guard let descriptor = hub.descriptor(id) else { return false }
        return descriptor.maxDemand <= .event
    }

    private func subscribe(_ hub: any SensorHubProviding, _ ids: Set<MetricID>, _ demand: SampleDemand) -> ObservationToken {
        hub.subscribe(ids, demand: demand) { [weak self] readings in
            self?.receive(readings)
        }
    }

    private func receive(_ incoming: [MetricReading]) {
        guard isOpen else { return }
        let readings = incoming.flatMap(mirrored)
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

extension TelemetrySampler {
    /// A brightness change event stays as it is and also updates the leaves it describes: `[nits, slider %]`.
    fileprivate func mirrored(_ reading: MetricReading) -> [MetricReading] {
        guard reading.id == Self.brightnessEvents else { return [reading] }
        guard case .vector(let values) = reading.value, let nits = values.first else { return [reading] }
        var out = [reading, MetricReading(id: "display.nits", value: .number(nits), date: reading.date)]
        if values.count > 1 { out.append(MetricReading(id: "display.brightness", value: .number(values[1]), date: reading.date)) }
        return out
    }
}
