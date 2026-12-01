import Foundation
import QalmCore

/// The conditions that change sampling rates (spec 4.1).
struct PowerConditions: Sendable, Equatable {
    var onBattery = false
    var lowPowerMode = false
    /// `ProcessInfo.thermalState` at `.serious` or above.
    var thermalSerious = false
    /// Screen asleep or locked: every timer is suspended.
    var screenOff = false

    @MainActor init(_ power: any PowerStateProviding) {
        onBattery = power.source == .battery
        lowPowerMode = power.isLowPowerMode
        thermalSerious = power.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        screenOff = power.isScreenAsleepOrLocked
    }

    init(onBattery: Bool = false, lowPowerMode: Bool = false, thermalSerious: Bool = false, screenOff: Bool = false) {
        self.onBattery = onBattery
        self.lowPowerMode = lowPowerMode
        self.thermalSerious = thermalSerious
        self.screenOff = screenOff
    }
}

/// Pure rules for timer intervals and effective tiers, unit-tested without a clock.
enum TierPolicy {
    /// Seconds between ticks for a timed tier, or nil when no timer may run.
    ///
    /// slow 60 s; ambient 5 s on AC, 10 s on battery, 30 s in Low Power Mode; live 1 Hz (0.5 Hz in
    /// Low Power Mode); fast 4 Hz on AC, 2 Hz on battery, as live in Low Power Mode. At thermal state
    /// `.serious` or above every timed tier halves its rate. Nothing while the screen is off.
    static func interval(_ tier: SampleDemand, _ conditions: PowerConditions) -> TimeInterval? {
        guard tier.isTimed, !conditions.screenOff else { return nil }
        var seconds: TimeInterval
        switch tier {
        case .slow: seconds = 60
        case .ambient: seconds = conditions.lowPowerMode ? 30 : conditions.onBattery ? 10 : 5
        case .live: seconds = conditions.lowPowerMode ? 2 : 1
        case .fast: seconds = conditions.lowPowerMode ? 2 : conditions.onBattery ? 0.5 : 0.25
        case .passive, .event: return nil
        }
        if conditions.thermalSerious { seconds *= 2 }
        return seconds
    }

    /// Timer leeway: 10%, or 20% for ambient and slow, so the system can coalesce wake-ups.
    static func leeway(_ tier: SampleDemand, interval: TimeInterval) -> TimeInterval {
        interval * (tier <= .ambient ? 0.2 : 0.1)
    }

    /// The demand one probe runs at: the highest non-passive subscriber demand on any of its
    /// metrics, each capped by that metric's `maxDemand`, then lowered by `demotions` tiers
    /// (never below `.slow` once it was timed). `.passive` never raises anything.
    static func effectiveDemand(subscriberDemands: [(demand: SampleDemand, maxDemand: SampleDemand)],
                                demotions: Int = 0) -> SampleDemand? {
        let capped = subscriberDemands.filter { $0.demand != .passive }.map { min($0.demand, $0.maxDemand) }
        guard var top = capped.max() else { return nil }
        if top.isTimed, demotions > 0 {
            let lowered = max(SampleDemand.slow.rawValue, top.rawValue - demotions)
            top = SampleDemand(rawValue: lowered) ?? .slow
        }
        return top
    }
}

/// Range checks applied to every value from an undocumented source before it is published (4.4).
enum RangeCheck {
    static func accepts(_ value: MetricValue, unit: MetricUnit) -> Bool {
        switch value {
        case .number(let v): return accepts(v, unit: unit)
        case .vector(let values): return values.allSatisfy { accepts($0, unit: unit) }
        case .text, .flag: return true
        }
    }

    static func accepts(_ v: Double, unit: MetricUnit) -> Bool {
        guard v.isFinite else { return false }
        switch unit {
        case .celsius: return (-20...130).contains(v)
        case .watts: return abs(v) <= 200
        case .percent: return (0...100.5).contains(v)
        case .ratio: return (0...1.0001).contains(v)
        case .nits: return (0...10_000).contains(v)
        case .lux: return (0...200_000).contains(v)
        case .volts: return (0...60).contains(v)
        default: return true
        }
    }
}
