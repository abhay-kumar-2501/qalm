import Foundation
import QalmCore

// Charge advisor (spec 10.7). Read-only: it advises and never limits charging; no SMC write
// exists in the code. The card sits on the ELEC page; "Tell me at 80%" is off by default.

public extension SettingKey where Value == Bool {
    /// `telemetry.advisor.notify`: post an Island activity when a charging battery crosses the level.
    static var advisorNotify: SettingKey<Bool> { SettingKey<Bool>("telemetry.advisor.notify", default: false) }
}

public extension SettingKey where Value == Int {
    /// `telemetry.advisor.level`: the percentage "Tell me at" watches (default 80).
    static var advisorLevel: SettingKey<Int> { SettingKey<Int>("telemetry.advisor.level", default: 80) }
}

/// What the advisor knows. Everything is optional: a missing leaf leaves its line out.
public struct ChargeFacts: Sendable, Equatable {
    public var healthPercent: Double?
    public var cycles: Double?
    public var designCycles: Double?
    public var cellImbalanceMillivolts: Double?
    public var percent: Double?
    public var isCharging: Bool?
    public var onAdapter: Bool?
    /// Seconds spent at 100% on the adapter since qalm started sampling.
    public var secondsFullOnAdapter: TimeInterval
    public var batteryCelsius: Double?
    /// Optimized Battery Charging is holding the charge now (the probe's `battery.chargeLimit` text).
    public var isHoldingCharge: Bool

    public init(healthPercent: Double? = nil, cycles: Double? = nil, designCycles: Double? = nil,
                cellImbalanceMillivolts: Double? = nil, percent: Double? = nil, isCharging: Bool? = nil,
                onAdapter: Bool? = nil, secondsFullOnAdapter: TimeInterval = 0, batteryCelsius: Double? = nil,
                isHoldingCharge: Bool = false) {
        self.healthPercent = healthPercent
        self.cycles = cycles
        self.designCycles = designCycles
        self.cellImbalanceMillivolts = cellImbalanceMillivolts
        self.percent = percent
        self.isCharging = isCharging
        self.onAdapter = onAdapter
        self.secondsFullOnAdapter = secondsFullOnAdapter
        self.batteryCelsius = batteryCelsius
        self.isHoldingCharge = isHoldingCharge
    }
}

public struct ChargeAdviceLine: Sendable, Equatable {
    public var text: String
    /// `.normal` for information, `.caution` for something worth acting on.
    public var tone: MetricState
}

public enum ChargeAdvisor {
    /// Plain advice, most important first. Never empty when any fact is known.
    public static func advise(_ f: ChargeFacts) -> [ChargeAdviceLine] {
        var lines: [ChargeAdviceLine] = []
        if let health = f.healthPercent {
            if health >= 90 {
                lines.append(.init(text: "Battery health is \(Int(health.rounded()))%. It holds nearly its original capacity.", tone: .normal))
            } else if health >= 80 {
                lines.append(.init(text: "Battery health is \(Int(health.rounded()))%. Some wear is normal at this age.", tone: .normal))
            } else {
                lines.append(.init(text: "Battery health is \(Int(health.rounded()))%, below the 80% mark Apple uses for a service check.", tone: .caution))
            }
        }
        if let cycles = f.cycles, let design = f.designCycles, design > 0 {
            let used = cycles / design
            let phrase = "\(Int(cycles)) of \(Int(design)) rated charge cycles used."
            lines.append(.init(text: used >= 0.8 ? phrase + " Plan for a replacement soon." : phrase,
                               tone: used >= 0.8 ? .caution : .normal))
        } else if let cycles = f.cycles {
            lines.append(.init(text: "\(Int(cycles)) charge cycles so far.", tone: .normal))
        }
        if let spread = f.cellImbalanceMillivolts {
            if spread > 50 {
                lines.append(.init(text: "The cells differ by \(Int(spread.rounded())) mV. A full charge and discharge can help them balance; if it stays, have it checked.", tone: .caution))
            } else {
                lines.append(.init(text: "Cells are balanced (\(Int(spread.rounded())) mV apart).", tone: .normal))
            }
        }
        if f.onAdapter == true, let percent = f.percent, percent >= 99.5 {
            let hours = f.secondsFullOnAdapter / 3600
            if f.secondsFullOnAdapter >= 4 * 3600 {
                lines.append(.init(text: String(format: "It has sat at 100%% on the adapter for %.1f h since qalm started. Unplugging around 80%% when you can, or turning on Optimized Battery Charging, is gentler on the cell.", hours), tone: .caution))
            } else {
                lines.append(.init(text: "Fully charged on the adapter.", tone: .normal))
            }
        }
        if let temperature = f.batteryCelsius, f.isCharging == true, temperature >= 38 {
            lines.append(.init(text: "The battery is \(Int(temperature.rounded())) °C while charging. Warm cells age faster; ease the load or give it some air.", tone: .caution))
        }
        if f.isHoldingCharge {
            lines.append(.init(text: "Optimized Battery Charging is holding the charge for now.", tone: .normal))
        }
        return lines
    }
}

/// Counts time spent at 100% on the adapter from the readings it is given. Gaps longer than
/// `maximumGap` are not counted in full, so a sleeping Mac does not look like hours of full charge.
public struct FullChargeClock: Sendable {
    public static let maximumGap: TimeInterval = 15 * 60
    public private(set) var seconds: TimeInterval = 0
    private var last: (date: Date, isFull: Bool)?   // not Equatable: a tuple

    public init() {}

    public mutating func note(percent: Double?, onAdapter: Bool?, at date: Date) {
        if let last, last.isFull {
            seconds += min(max(date.timeIntervalSince(last.date), 0), Self.maximumGap)
        }
        let full = (percent ?? 0) >= 99.5 && onAdapter == true
        last = (date, full)
    }
}

/// "Tell me at 80%": true when a charging battery goes from below `level` to `level` or more.
public enum ChargeCrossing {
    public static func crossed(previous: Double?, current: Double, level: Double, isCharging: Bool) -> Bool {
        guard isCharging, let previous else { return false }
        return previous < level && current >= level
    }
}

/// Whether a `power.source` value means "on the adapter". The leaf's exact shape is the probe's
/// choice, so this accepts text, a flag or a number.
public enum PowerSourceReading {
    public static func isOnAdapter(_ value: MetricValue?) -> Bool? {
        guard let value else { return nil }
        switch value {
        case .flag(let on): return on
        case .number(let n): return n > 0
        case .vector: return nil
        case .text(let text):
            let lower = text.lowercased()
            if lower.contains("battery") { return false }
            if lower.contains("ac") || lower.contains("adapter") || lower.contains("external") || lower.contains("charger") { return true }
            return nil
        }
    }
}

/// Keeps the clock and the "tell me" level watch running while the feature is on, from `passive`
/// subscriptions: it never starts or speeds up a sensor timer (spec 4.2).
@MainActor public final class ChargeTracker {
    private let hub: @MainActor () -> any SensorHubProviding
    private let settings: any SettingsStoring
    private let activities: any ActivityPosting
    private let openBatterySettings: @MainActor () -> Void
    private var token: ObservationToken?
    private var lastPercent: Double?
    public private(set) var clock = FullChargeClock()

    public init(hub: @escaping @MainActor () -> any SensorHubProviding, settings: any SettingsStoring,
                activities: any ActivityPosting, openBatterySettings: @escaping @MainActor () -> Void) {
        self.hub = hub
        self.settings = settings
        self.activities = activities
        self.openBatterySettings = openBatterySettings
    }

    public func start() {
        guard token == nil else { return }
        token = hub().subscribe(["battery.percent", "power.source", "battery.isCharging"], demand: .passive) { [weak self] readings in
            self?.handle(readings)
        }
    }

    public func stop() {
        token?.cancel()
        token = nil
        lastPercent = nil
        clock = FullChargeClock()
    }

    public var isRunning: Bool { token != nil }

    func handle(_ readings: [MetricReading]) {
        let hub = hub()
        guard let date = readings.map(\.date).max() else { return }
        let percent = hub.latest("battery.percent")?.value.number
        let onAdapter = PowerSourceReading.isOnAdapter(hub.latest("power.source")?.value)
        clock.note(percent: percent, onAdapter: onAdapter, at: date)
        let charging = hub.latest("battery.isCharging").map { MetricPresentation.isTruthy($0.value) } ?? false
        defer { if let percent { lastPercent = percent } }
        guard let percent, settings.get(.advisorNotify) else { return }
        let level = Double(settings.get(.advisorLevel))
        if ChargeCrossing.crossed(previous: lastPercent, current: percent, level: level, isCharging: charging) {
            let open = openBatterySettings
            activities.post(Activity(
                id: "telemetry.chargeLevel", kind: .power, lifetime: .transient(seconds: 10), urgency: .normal,
                glyph: ActivityGlyph(symbol: "battery.75percent", tint: .accent, progress: percent / 100),
                readout: .text("\(Int(percent.rounded()))%"), title: "Battery at \(Int(percent.rounded()))%",
                subtitle: "You asked to be told at \(Int(level))%.", rows: [],
                actions: [ActivityAction(id: "openBatterySettings", title: "Battery settings", symbol: "gearshape", run: { open() })]))
        }
    }

    /// The probe says "Optimized Battery Charging is holding the charge" while it does, and
    /// "Not engaged" otherwise.
    static func isHoldingCharge(_ value: MetricValue?) -> Bool {
        guard case .text(let text)? = value else { return false }
        return text.lowercased().contains("holding the charge")
    }

    /// The facts the advisor card shows, from what the hub holds now.
    public func facts() -> ChargeFacts {
        let hub = hub()
        func number(_ id: MetricID) -> Double? { hub.latest(id)?.value.number }
        var imbalance = number("battery.cellImbalance")
        if let d = hub.descriptor("battery.cellImbalance"), d.unit == .volts, let v = imbalance { imbalance = v * 1000 }
        return ChargeFacts(
            healthPercent: number("battery.health"), cycles: number("battery.cycles"),
            designCycles: number("battery.designCycles"), cellImbalanceMillivolts: imbalance,
            percent: number("battery.percent"),
            isCharging: hub.latest("battery.isCharging").map { MetricPresentation.isTruthy($0.value) },
            onAdapter: PowerSourceReading.isOnAdapter(hub.latest("power.source")?.value),
            secondsFullOnAdapter: clock.seconds, batteryCelsius: number("thermal.battery"),
            isHoldingCharge: Self.isHoldingCharge(hub.latest("battery.chargeLimit")?.value))
    }
}
