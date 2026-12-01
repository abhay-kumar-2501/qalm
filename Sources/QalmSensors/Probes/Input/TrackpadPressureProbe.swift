import AppKit
import Foundation
import QalmCore

/// Whether the public Force Touch pressure API is available (class P): `NSEvent.pressure` and
/// `.stage` delivered to `NSView.pressureChange(with:)`, configured with `NSPressureConfiguration`.
///
/// The value is a capability flag, not a stream: true when the API is present in this AppKit.
/// No public call says whether the attached trackpad has Force Touch (that is `trackpad.info`,
/// class X); without it, pressure events still arrive but only as a click (stage 0 or 1).
/// Events reach only qalm's own windows, while clicking over them. Read once.
final class TrackpadPressureProbe: SensorProbe, @unchecked Sendable {
    static let id = "trackpad.pressure"
    static let isUndocumented = false
    static let title = "Trackpad pressure API (NSEvent)"
    static let metricIDs: [MetricID] = ["trackpad.pressureEvents"]

    /// The API is present when the configuration class exists and NSEvent answers both selectors.
    static func apiAvailable(hasConfigurationClass: Bool, eventRespondsToPressure: Bool, eventRespondsToStage: Bool) -> Bool {
        hasConfigurationClass && eventRespondsToPressure && eventRespondsToStage
    }

    static func liveAvailability() -> Bool {
        apiAvailable(hasConfigurationClass: NSClassFromString("NSPressureConfiguration") != nil,
                     eventRespondsToPressure: NSEvent.instancesRespond(to: NSSelectorFromString("pressure")),
                     eventRespondsToStage: NSEvent.instancesRespond(to: NSSelectorFromString("stage")))
    }

    private lazy var available = Self.liveAvailability()

    func discover() -> [MetricDescriptor] {
        _ = available  // the first selector lookup costs a few ms; pay it here, not in sample()
        return [.leaf("trackpad.pressureEvents", "Pressure events (public API)", short: "PRES", unit: .none,
               source: .publicAPI("NSEvent.pressure, NSEvent.stage, NSPressureConfiguration"), maxDemand: .event,
               note: "The public pressure API is available. It is normalised 0–1 and tied to click stages; it arrives only in qalm's own windows while clicking. Force Touch support is shown in Trackpad")]
    }

    func sample() -> [MetricReading] {
        [.flag("trackpad.pressureEvents", available)]
    }
}
