import Foundation

/// How a metric that the timers and events never keep current is read (spec 4.5, "on demand").
public enum OnDemandRead: String, Sendable, Equatable, CaseIterable {
    /// A slow read run only when the user asks, through `refresh` ("Load system sleep history",
    /// `pmset -g log`).
    case load
    /// The value is masked everywhere; `reveal` returns it to the caller alone ("Reveal" on the
    /// serial number).
    case reveal
    /// A feature measures it on the user's request and hands it in with `record` (the network
    /// test's `network.quality`).
    case recorded

    /// The button title for the drill-down.
    public var actionTitle: String {
        switch self {
        case .load: "Load"
        case .reveal: "Reveal"
        case .recorded: "Measure"
        }
    }
}

/// The hub's ring-buffer sizes (spec 4.3), shared by the live hub and the fakes.
public enum MetricHistory {
    /// Slots per metric: 10 minutes at the ambient-to-live rates.
    public static let slots = 720
    /// Slots for a metric whose probe may run at `fast` (10 minutes at 4 Hz).
    public static let fastSlots = 2_400
    /// Samples older than this are skipped when read.
    public static let window: TimeInterval = 600

    /// Slots kept for a metric with this descriptor; 0 when it keeps no history.
    public static func capacity(for descriptor: MetricDescriptor) -> Int {
        guard descriptor.keepsHistory else { return 0 }
        return descriptor.maxDemand == .fast ? fastSlots : slots
    }

    /// The history ID of one element of a vector metric: `cpu.load.perCore[3]`.
    public static func elementID(_ id: MetricID, _ index: Int) -> MetricID {
        MetricID("\(id.rawValue)[\(index)]")
    }
}

public extension SensorHubProviding {
    func historyCapacity(_ id: MetricID) -> Int {
        descriptor(id).map(MetricHistory.capacity(for:)) ?? 0
    }

    func history(_ id: MetricID, element: Int) -> [MetricSample] {
        history(MetricHistory.elementID(id, element))
    }

    func onDemandRead(_ id: MetricID) -> OnDemandRead? { nil }

    /// Default: one snapshot of the metrics' categories, narrowed to `ids`.
    func refresh(_ ids: Set<MetricID>) async -> [MetricReading] {
        let categories = Set(ids.compactMap { descriptor($0)?.category })
        guard !categories.isEmpty else { return [] }
        return await snapshot(categories).filter { ids.contains($0.id) }
    }

    func reveal(_ id: MetricID) async -> MetricReading? { nil }

    func record(_ readings: [MetricReading]) {}
}
