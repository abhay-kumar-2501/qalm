import Foundation

// Sensor contracts, spec section 3.3. Frozen: change only through "v2 Core contract changes"
// at the end of docs/V2-SPEC.md.

/// One leaf of the data taxonomy (spec 0A), `"<domain>.<name>"`, e.g. `"battery.power"`.
/// The category lives in the descriptor (and in `MetricTaxonomy`), not in the ID.
public struct MetricID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral,
                        CustomStringConvertible, Comparable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
    public static func < (lhs: MetricID, rhs: MetricID) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The twelve categories of the data taxonomy (0A), one dashboard page each.
public enum MetricCategory: String, Codable, Sendable, CaseIterable {
    case power, thermal, compute, memory, storage, display, audioCapture, input, connectivity, peripherals, system, security

    /// The dashboard page code shown in the small chip (spec 5.6).
    public var pageCode: String {
        switch self {
        case .power: "ELEC"
        case .thermal: "TEMP"
        case .compute: "ENG"
        case .memory: "MEM"
        case .storage: "STOR"
        case .display: "DSP"
        case .audioCapture: "AUD"
        case .input: "INPT"
        case .connectivity: "COM"
        case .peripherals: "PERI"
        case .system: "SYS"
        case .security: "SEC"
        }
    }

    /// Plain-words page title ("plain words first, cockpit shorthand second").
    public var title: String {
        switch self {
        case .power: "Battery & Power"
        case .thermal: "Thermal"
        case .compute: "CPU & GPU"
        case .memory: "Memory"
        case .storage: "Storage"
        case .display: "Display"
        case .audioCapture: "Audio & Capture"
        case .input: "Input & Lid"
        case .connectivity: "Network"
        case .peripherals: "Peripherals"
        case .system: "System"
        case .security: "Security"
        }
    }
}

public enum MetricUnit: Sendable, Equatable, Hashable {
    case nits, lux, percent, ratio, hertz, kilohertz, bits, decibels, dBm, celsius
    case volts, milliamperes, watts, milliampereHours, wattHours
    case bytes, bytesPerSecond, bitsPerSecond, megabitsPerSecond
    case grams, degrees, seconds, count, none
    case custom(String)

    /// The unit as printed after a value ("41.2 °C"). Empty for `.none` and `.ratio`.
    public var symbol: String {
        switch self {
        case .nits: "nits"
        case .lux: "lx"
        case .percent: "%"
        case .ratio: ""
        case .hertz: "Hz"
        case .kilohertz: "kHz"
        case .bits: "bit"
        case .decibels: "dB"
        case .dBm: "dBm"
        case .celsius: "°C"
        case .volts: "V"
        case .milliamperes: "mA"
        case .watts: "W"
        case .milliampereHours: "mAh"
        case .wattHours: "Wh"
        case .bytes: "B"
        case .bytesPerSecond: "B/s"
        case .bitsPerSecond: "bit/s"
        case .megabitsPerSecond: "Mbit/s"
        case .grams: "g"
        case .degrees: "°"
        case .seconds: "s"
        case .count: ""
        case .none: ""
        case .custom(let s): s
        }
    }
}

public enum MetricValue: Sendable, Equatable {
    case number(Double)
    case vector([Double])                            // per-core load, cell voltages
    case text(String)
    case flag(Bool)

    public var number: Double? { if case .number(let v) = self { v } else { nil } }
    public var vector: [Double]? { if case .vector(let v) = self { v } else { nil } }
    public var text: String? { if case .text(let v) = self { v } else { nil } }
    public var flag: Bool? { if case .flag(let v) = self { v } else { nil } }
}

public enum MetricSource: Sendable, Equatable {
    case publicAPI(String)                           // "IOPSCopyPowerSourcesInfo"
    case undocumentedKey(String)                     // "IORegistry AppleSmartBattery.Temperature"
    case privateFramework(String)                    // "DisplayServices.DisplayServicesGetBrightness"
    case commandLine(String)                         // "/usr/sbin/spctl --status"
    case derived(String)                             // "battery.voltage × battery.amperage"

    /// True for `undocumentedKey` and `privateFramework`.
    public var isUndocumented: Bool {
        switch self {
        case .undocumentedKey, .privateFramework: true
        case .publicAPI, .commandLine, .derived: false
        }
    }

    /// The text after the case, for the drill-down's source caption.
    public var detail: String {
        switch self {
        case .publicAPI(let s), .undocumentedKey(let s), .privateFramework(let s), .commandLine(let s), .derived(let s): s
        }
    }
}

/// How often a consumer wants a value. The hub runs each probe at the highest demand of its
/// live subscribers and stops it when there are none.
public enum SampleDemand: Int, Sendable, Comparable, CaseIterable {
    case passive = -1   // receive whatever events and other consumers' sampling produce; never start or speed up a timer (10B.2)
    case event = 0      // notification-driven only; no timer
    case slow           // every 60 s
    case ambient        // every 5 s on AC, 10 s on battery, 30 s in Low Power Mode
    case live           // 1 Hz (0.5 Hz in Low Power Mode)
    case fast           // 4 Hz on AC, 2 Hz on battery, same as live in Low Power Mode

    public static func < (lhs: SampleDemand, rhs: SampleDemand) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Whether this demand needs a timer at all.
    public var isTimed: Bool { self >= .slow }
}

/// NORMAL, CAUTION or WARNING (spec 5.2): the fixed state words, derived from descriptor thresholds.
public enum MetricState: String, Sendable, Equatable, Comparable, CaseIterable {
    case normal, caution, warning

    public var word: String { rawValue.uppercased() }

    private var rank: Int { switch self { case .normal: 0; case .caution: 1; case .warning: 2 } }
    public static func < (lhs: MetricState, rhs: MetricState) -> Bool { lhs.rank < rhs.rank }
}

public struct MetricDescriptor: Sendable, Identifiable {
    public let id: MetricID
    public let category: MetricCategory
    public let title: String                         // "Battery temperature"
    public let shortLabel: String                    // at most 4 characters, for the menu bar: "BAT°"
    public let unit: MetricUnit
    public let source: MetricSource
    public let maxDemand: SampleDemand               // the probe refuses to run faster than this
    public let range: ClosedRange<Double>?           // gauge scale
    public let warnAbove: Double?, criticalAbove: Double?
    public let warnBelow: Double?, criticalBelow: Double?
    public let fractionDigits: Int
    public let keepsHistory: Bool
    public let isIdentifying: Bool                   // serial numbers, SSID, addresses: excluded from export by default
    public let note: String?                         // shown in the drill-down, e.g. "estimated from panel maximum"

    public init(id: MetricID, category: MetricCategory, title: String, shortLabel: String, unit: MetricUnit,
                source: MetricSource, maxDemand: SampleDemand, range: ClosedRange<Double>? = nil,
                warnAbove: Double? = nil, criticalAbove: Double? = nil,
                warnBelow: Double? = nil, criticalBelow: Double? = nil,
                fractionDigits: Int = 0, keepsHistory: Bool = false, isIdentifying: Bool = false,
                note: String? = nil) {
        self.id = id
        self.category = category
        self.title = title
        self.shortLabel = shortLabel
        self.unit = unit
        self.source = source
        self.maxDemand = maxDemand
        self.range = range
        self.warnAbove = warnAbove
        self.criticalAbove = criticalAbove
        self.warnBelow = warnBelow
        self.criticalBelow = criticalBelow
        self.fractionDigits = fractionDigits
        self.keepsHistory = keepsHistory
        self.isIdentifying = isIdentifying
        self.note = note
    }

    /// State of a numeric value against this descriptor's thresholds: `criticalAbove` and
    /// `criticalBelow` give warning; `warnAbove` and `warnBelow` give caution (spec 5.2).
    public func state(for value: Double) -> MetricState {
        if let c = criticalAbove, value >= c { return .warning }
        if let c = criticalBelow, value <= c { return .warning }
        if let w = warnAbove, value >= w { return .caution }
        if let w = warnBelow, value <= w { return .caution }
        return .normal
    }
}

public struct MetricReading: Sendable, Equatable {
    public let id: MetricID
    public let value: MetricValue
    public let date: Date
    public enum Quality: Sendable { case measured, estimated, stale }
    public let quality: Quality

    public init(id: MetricID, value: MetricValue, date: Date = Date(), quality: Quality = .measured) {
        self.id = id
        self.value = value
        self.date = date
        self.quality = quality
    }
}

public struct MetricSample: Sendable, Equatable {
    public let date: Date
    public let value: Double
    public init(date: Date, value: Double) {
        self.date = date
        self.value = value
    }
}

/// Diagnostics for the hub (spec 4.6, 12): what runs right now.
public struct SensorLoad: Sendable, Equatable {
    /// Timed tiers with a running timer (never contains `.passive` or `.event`).
    public var timedTiers: Set<SampleDemand>
    /// Probes currently constructed and sampling or listening.
    public var runningProbes: Int
    /// Timers currently scheduled by the hub.
    public var timers: Int
    /// Readings produced per second, averaged over the last minute.
    public var samplesPerSecond: Double
    /// Live force-stream subscribers.
    public var forceSubscribers: Int
    /// Calls into `PrivateSymbol.load` since launch (debug counter, spec 4.6 item 3).
    public var privateSymbolLoads: Int

    public init(timedTiers: Set<SampleDemand> = [], runningProbes: Int = 0, timers: Int = 0,
                samplesPerSecond: Double = 0, forceSubscribers: Int = 0, privateSymbolLoads: Int = 0) {
        self.timedTiers = timedTiers
        self.runningProbes = runningProbes
        self.timers = timers
        self.samplesPerSecond = samplesPerSecond
        self.forceSubscribers = forceSubscribers
        self.privateSymbolLoads = privateSymbolLoads
    }

    public static let idle = SensorLoad()
}

@MainActor public protocol SensorHubProviding: AnyObject {
    /// Metrics that exist on this Mac right now. A metric whose probe failed is not listed.
    var catalog: [MetricDescriptor] { get }
    func descriptor(_ id: MetricID) -> MetricDescriptor?
    func latest(_ id: MetricID) -> MetricReading?
    /// Copy of the ring buffer, oldest first. Empty for metrics with keepsHistory == false.
    func history(_ id: MetricID) -> [MetricSample]
    /// Readings arrive on the main actor, batched per sampling tick. Cancel the token to drop demand.
    func subscribe(_ ids: Set<MetricID>, demand: SampleDemand,
                   _ onUpdate: @escaping @MainActor ([MetricReading]) -> Void) -> ObservationToken
    /// One fresh read of every metric in the categories, including slow ones. Used by export.
    func snapshot(_ categories: Set<MetricCategory>) async -> [MetricReading]
    func observeCatalog(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken
    /// Diagnostics: running probes, current timers, samples per second.
    var load: SensorLoad { get }

    // Additions after the v2 freeze. Each has a default in the extension in
    // `SensorHubRequests.swift`, so existing hubs and fakes compile unchanged.

    /// Ring-buffer slots the hub keeps for `id`; 0 when the metric keeps no history.
    func historyCapacity(_ id: MetricID) -> Int
    /// History of one element of a vector metric (`cpu.load.perCore` core 3), oldest first.
    func history(_ id: MetricID, element: Int) -> [MetricSample]
    /// How `id` is read on request, or nil for a metric the timers and events keep current.
    func onDemandRead(_ id: MetricID) -> OnDemandRead?
    /// One explicit, fresh read of the metrics, including `OnDemandRead.load` metrics that no
    /// timer, prime read or snapshot ever runs. The readings are stored, kept in history and
    /// delivered to subscribers like a tick; the call starts no timer. User-initiated only.
    func refresh(_ ids: Set<MetricID>) async -> [MetricReading]
    /// The unmasked value of an `OnDemandRead.reveal` metric, for the caller alone: never stored,
    /// delivered, kept in history, exported or sent anywhere by the hub. nil when not revealable.
    func reveal(_ id: MetricID) async -> MetricReading?
    /// Hands the hub readings a feature measured itself on the user's request (the network test
    /// produces `network.quality`). Accepted only for metrics whose `onDemandRead` is `.recorded`;
    /// stored, kept in history and delivered like a tick.
    func record(_ readings: [MetricReading])
}

public struct ForceFrame: Sendable, Equatable {
    public let grams: Double?                        // nil when the path gives only a normalised value
    public let normalized: Double                    // 0...1 of the path's range
    public let contacts: Int                         // fingers or conductive contacts on the pad
    public let timestamp: TimeInterval
    /// The touching contacts of this frame when the path reports them, empty otherwise. Used only
    /// to draw the current frame: never stored, never turned into gestures.
    public let touches: [ForceContact]

    public init(grams: Double?, normalized: Double, contacts: Int, timestamp: TimeInterval,
                touches: [ForceContact] = []) {
        self.grams = grams
        self.normalized = normalized
        self.contacts = contacts
        self.timestamp = timestamp
        self.touches = touches
    }
}

/// One touching contact of a force frame.
public struct ForceContact: Sendable, Equatable, Hashable {
    /// The driver's contact identifier, stable while the contact stays on the pad.
    public var id: Int
    /// Position normalised 0...1, origin bottom-left of the sensing surface.
    public var x: Double
    public var y: Double
    /// This contact's pressure (roughly grams on the contact path, uncalibrated).
    public var pressure: Double
    /// Ellipse axes in millimetres.
    public var majorAxis: Double
    public var minorAxis: Double
    /// Ellipse angle in radians.
    public var angle: Double

    public init(id: Int, x: Double, y: Double, pressure: Double,
                majorAxis: Double = 0, minorAxis: Double = 0, angle: Double = 0) {
        self.id = id
        self.x = x
        self.y = y
        self.pressure = pressure
        self.majorAxis = majorAxis
        self.minorAxis = minorAxis
        self.angle = angle
    }
}

@MainActor public protocol TrackpadForceProviding: AnyObject {
    var isAvailable: Bool { get }                    // false when the private path is off or failed
    /// Frames are delivered only while the token lives. Only QalmScale may call this, and only
    /// while its panel is on screen.
    func start(_ onFrame: @escaping @MainActor (ForceFrame) -> Void) -> ObservationToken

    // Additions after the v2 freeze, with defaults (nil) in the extension in `TrackpadSurface.swift`.

    /// The force device's MultitouchSupport family ID, once a `start` has resolved the device;
    /// nil before that or when the path does not report it. The scale stores it with a calibration.
    var deviceFamilyID: Int? { get }
    /// The force device's sensor surface, once resolved; nil when unknown.
    var surface: TrackpadSurface? { get }
}

// MARK: - Defaults installed before the shell replaces them

/// The hub while sensors are off (`feature.sensors.enabled` false) or before the shell installs
/// the live one: an empty catalogue, no timers, nothing ever delivered.
@MainActor public final class NoSensors: SensorHubProviding {
    public init() {}
    public var catalog: [MetricDescriptor] { [] }
    public func descriptor(_ id: MetricID) -> MetricDescriptor? { nil }
    public func latest(_ id: MetricID) -> MetricReading? { nil }
    public func history(_ id: MetricID) -> [MetricSample] { [] }
    public func subscribe(_ ids: Set<MetricID>, demand: SampleDemand,
                          _ onUpdate: @escaping @MainActor ([MetricReading]) -> Void) -> ObservationToken {
        ObservationToken {}
    }
    public func snapshot(_ categories: Set<MetricCategory>) async -> [MetricReading] { [] }
    public func observeCatalog(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken { ObservationToken {} }
    public var load: SensorLoad { .idle }
}

/// Force path absent: `isAvailable` is false and `start` delivers nothing.
@MainActor public final class NoTrackpadForce: TrackpadForceProviding {
    public init() {}
    public var isAvailable: Bool { false }
    public func start(_ onFrame: @escaping @MainActor (ForceFrame) -> Void) -> ObservationToken { ObservationToken {} }
}
