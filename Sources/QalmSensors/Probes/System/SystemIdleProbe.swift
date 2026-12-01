import CoreGraphics
import Foundation
import QalmCore

/// Seconds since the last keyboard, mouse or trackpad input (spec 4.5 "User activity").
/// `CGEventSourceSecondsSinceLastEventType(.combinedSessionState, kCGAnyInputEventType)` is a public
/// call; verified on this Mac to need no permission (no Input Monitoring, no Accessibility: it only
/// reads a counter and does not observe events). Never polled: `maxDemand` is `.event`, so the hub
/// calls `sample()` only when a consumer asks (an "idle for N minutes" rule re-arms a one-shot timer).
final class SystemIdleProbe: SensorProbe, @unchecked Sendable {
    static let id = "system.idle"
    static let isUndocumented = false
    static let title = "Time since last input"
    static let metricIDs: [MetricID] = ["system.idleTime"]

    func discover() -> [MetricDescriptor] {
        guard Self.idleSeconds() != nil else { return [] }
        return [.leaf("system.idleTime", "Idle time", short: "IDLE", unit: .seconds,
                      source: .publicAPI("CGEventSourceSecondsSinceLastEventType"), maxDemand: .event,
                      digits: 0, note: "Read on demand, never polled")]
    }

    func sample() -> [MetricReading] {
        guard let seconds = Self.idleSeconds() else { return [] }
        return [.number("system.idleTime", seconds)]
    }

    /// kCGAnyInputEventType is `~0`.
    static func idleSeconds() -> Double? {
        guard let any = CGEventType(rawValue: ~0) else { return nil }
        return sanitize(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any))
    }

    /// Whole seconds; nil for NaN, negative or absurd (over a year) values.
    static func sanitize(_ raw: Double) -> Double? {
        guard raw.isFinite, raw >= 0, raw < 31_536_000 else { return nil }
        return raw.rounded()
    }
}
