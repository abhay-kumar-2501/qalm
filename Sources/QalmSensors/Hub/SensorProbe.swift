import Foundation
import QalmCore

/// One data source (spec 4.1). A probe produces several metrics from one read.
///
/// Probes are classes confined to the hub's serial queue: the engine calls `discover`, `sample`,
/// `startEvents` and `stopEvents` only from there, so a probe may keep state (previous counters
/// for deltas, an open connection) without locks. `emit` may be called from any thread.
protocol SensorProbe: AnyObject, Sendable {
    /// "battery.registry". Also the quarantine key for undocumented probes.
    static var id: String { get }
    /// True when any metric of this probe comes from an undocumented key or a private framework.
    /// Such a probe is never constructed while `sensors.undocumented` is off.
    static var isUndocumented: Bool { get }
    /// True when the undocumented part is a private framework reached with `dlopen` (class X),
    /// false when it is undocumented keys in a public framework (class U).
    static var usesPrivateFramework: Bool { get }
    /// Plain-words name for Settings > Sensors and the quarantine notice.
    static var title: String { get }
    /// Every metric this probe can produce. `discover()` returns a subset; `TaxonomyTests` checks
    /// that each is a leaf of 0A and that no two probes declare the same one.
    static var metricIDs: [MetricID] { get }
    /// Called once, off the main thread. Return [] to hide every metric of this probe on this Mac.
    func discover() -> [MetricDescriptor]
    /// One read. Must not block longer than `budget`. Never throws: a failed read returns [] and
    /// the hub marks the last values stale.
    func sample() -> [MetricReading]
    /// For event-driven probes: install listeners and call `emit` when a value changes.
    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void)
    func stopEvents()
    /// True when `startEvents` installs listeners (otherwise it is never called).
    var hasEvents: Bool { get }
    /// Seconds one `sample()` may take before it counts as an overrun (default 20 ms; CLI 3 s).
    var budget: TimeInterval { get }
    /// The hub reuses the last readings instead of calling `sample()` more often than this
    /// (SMART once an hour, Bluetooth once a minute, security posture every 10 minutes).
    var minimumInterval: TimeInterval { get }
    /// Metrics of this probe that are read only on request (spec 4.5). A probe whose metrics are
    /// all `.load` or `.recorded` is never sampled by a timer, a prime read or a snapshot;
    /// `.reveal` metrics are sampled masked as usual. Default: none.
    var onDemand: [MetricID: OnDemandRead] { get }
    /// The `.load` read (`SensorHubProviding.refresh`). Runs on a utility queue, NOT the hub's
    /// queue, so a slow command cannot stall the timers: it must not touch mutable probe state.
    func readOnDemand() -> [MetricReading]
    /// The unmasked value of a `.reveal` metric (`SensorHubProviding.reveal`). Same threading
    /// rule as `readOnDemand`. The hub hands it to the caller only and never stores it.
    func reveal(_ id: MetricID) -> MetricReading?
}

extension SensorProbe {
    static var usesPrivateFramework: Bool { false }
    var id: String { Self.id }
    var hasEvents: Bool { false }
    var budget: TimeInterval { 0.020 }
    var minimumInterval: TimeInterval { 0 }
    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {}
    func stopEvents() {}
    var onDemand: [MetricID: OnDemandRead] { [:] }
    func readOnDemand() -> [MetricReading] { [] }
    func reveal(_ id: MetricID) -> MetricReading? { nil }
    /// True when every metric is `.load` or `.recorded`: nothing to sample on a schedule.
    var isOnDemandOnly: Bool {
        let modes = onDemand
        return !Self.metricIDs.isEmpty && Self.metricIDs.allSatisfy { modes[$0] == .load || modes[$0] == .recorded }
    }
}

/// What probes may depend on besides the system: the user's opt-ins (spec 11.1).
struct SensorOptions: Sendable, Equatable {
    var undocumented = true
    /// "Show Wi-Fi network name": SSID, BSSID and country (also needs Location).
    var showWiFiName = false
    /// "All Bluetooth devices": IOBluetooth (also needs the plist key and the permission).
    var allBluetoothDevices = false
}

/// How the hub builds a probe. The type is known before construction, so an undocumented probe
/// is never even constructed while the setting is off.
struct ProbeFactory: Sendable {
    let id: String
    let title: String
    let isUndocumented: Bool
    let usesPrivateFramework: Bool
    let metricIDs: [MetricID]
    let make: @Sendable (SensorOptions) -> any SensorProbe

    init<P: SensorProbe>(_ type: P.Type, _ make: @escaping @Sendable (SensorOptions) -> P) {
        self.id = P.id
        self.title = P.title
        self.isUndocumented = P.isUndocumented
        self.usesPrivateFramework = P.usesPrivateFramework
        self.metricIDs = P.metricIDs
        self.make = { make($0) }
    }

    /// Source class as in SENSORS.md: P public, U undocumented keys, X private framework.
    var sourceClass: String { !isUndocumented ? "P" : usesPrivateFramework ? "X" : "U" }
}

// MARK: - Descriptor builder

extension MetricDescriptor {
    /// A descriptor whose category comes from `MetricTaxonomy` (0A is the single source of truth:
    /// a probe cannot file a leaf under the wrong page). `TaxonomyTests` checks every ID is a leaf.
    static func leaf(_ id: MetricID, _ title: String, short: String, unit: MetricUnit, source: MetricSource,
                     maxDemand: SampleDemand, range: ClosedRange<Double>? = nil,
                     warnAbove: Double? = nil, criticalAbove: Double? = nil,
                     warnBelow: Double? = nil, criticalBelow: Double? = nil,
                     digits: Int = 0, history: Bool = false, identifying: Bool = false,
                     note: String? = nil) -> MetricDescriptor {
        MetricDescriptor(id: id, category: MetricTaxonomy.leaf(id)?.category ?? .system, title: title,
                         shortLabel: String(short.prefix(4)), unit: unit, source: source, maxDemand: maxDemand,
                         range: range, warnAbove: warnAbove, criticalAbove: criticalAbove,
                         warnBelow: warnBelow, criticalBelow: criticalBelow, fractionDigits: digits,
                         keepsHistory: history, isIdentifying: identifying, note: note)
    }
}

extension MetricUnit {
    /// Units without a case in Core.
    static let megahertz = MetricUnit.custom("MHz")
    static let milliseconds = MetricUnit.custom("ms")
    static let millivolts = MetricUnit.custom("mV")
    static let perSecond = MetricUnit.custom("/s")
    static let hours = MetricUnit.custom("h")
    static let frames = MetricUnit.custom("frames")
    static let roundsPerMinute = MetricUnit.custom("RPM")
}

// MARK: - Reading shorthands

extension MetricReading {
    static func number(_ id: MetricID, _ value: Double, quality: Quality = .measured, at date: Date = Date()) -> MetricReading {
        MetricReading(id: id, value: .number(value), date: date, quality: quality)
    }
    static func text(_ id: MetricID, _ value: String, at date: Date = Date()) -> MetricReading {
        MetricReading(id: id, value: .text(value), date: date)
    }
    static func flag(_ id: MetricID, _ value: Bool, at date: Date = Date()) -> MetricReading {
        MetricReading(id: id, value: .flag(value), date: date)
    }
    static func vector(_ id: MetricID, _ value: [Double], at date: Date = Date()) -> MetricReading {
        MetricReading(id: id, value: .vector(value), date: date)
    }
}
