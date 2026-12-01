import ApplicationServices
import CoreBluetooth
import CoreGraphics
import CoreLocation
import EventKit
import Foundation
import QalmCore

/// What this app itself has been granted (spec 4.5 "This app", class P). Every call is a status
/// read that cannot prompt: `AXIsProcessTrusted()` (not the `...WithOptions` form with the prompt
/// flag), `CGPreflightScreenCaptureAccess()` (not `CGRequestScreenCaptureAccess`),
/// `EKEventStore.authorizationStatus(for:)`, `CLLocationManager().authorizationStatus` and
/// `CBManager.authorization` (a class property: it never creates a central manager, so it neither
/// touches Bluetooth nor needs the usage description to be read). Verified in an unbundled
/// process on this Mac: no prompt, no kill. IOBluetooth is never used.
final class SecurityAppGrantsProbe: SensorProbe, @unchecked Sendable {
    static let id = "security.appGrants"
    static let isUndocumented = false
    static let title = "This app's permissions"
    static let metricIDs: [MetricID] = ["security.appGrants"]
    /// The first `CLLocationManager()` loads CoreLocation: 200 ms measured, a few ms afterwards.
    var budget: TimeInterval { 0.5 }
    var minimumInterval: TimeInterval { 600 }

    func discover() -> [MetricDescriptor] {
        [.leaf("security.appGrants", "This app's permissions", short: "PERM", unit: .none,
               source: .publicAPI("AXIsProcessTrusted, CGPreflightScreenCaptureAccess, EKEventStore, CLLocationManager, CBManager"),
               maxDemand: .slow, note: "Status only; qalm never asks for these here")]
    }

    func sample() -> [MetricReading] {
        let calendar: Grant = switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .writeOnly: .writeOnly
        case .denied: .denied
        case .restricted: .restricted
        default: .notAsked
        }
        let location: Grant = switch CLLocationManager().authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: .granted
        case .denied: .denied
        case .restricted: .restricted
        default: .notAsked
        }
        let bluetooth: Grant = switch CBManager.authorization {
        case .allowedAlways: .granted
        case .denied: .denied
        case .restricted: .restricted
        default: .notAsked
        }
        return [.text("security.appGrants", Self.format(
            accessibility: AXIsProcessTrusted() ? .granted : .notGranted,
            screenRecording: CGPreflightScreenCaptureAccess() ? .granted : .notGranted,
            calendar: calendar, location: location, bluetooth: bluetooth))]
    }

    enum Grant: String, Sendable {
        case granted = "Granted", denied = "Denied", notAsked = "Not asked", restricted = "Restricted"
        case writeOnly = "Write only", notGranted = "Not granted"
    }

    /// "Accessibility: Granted · Screen Recording: Not granted · Calendar: Not asked · Location: Not asked · Bluetooth: Not asked"
    static func format(accessibility: Grant, screenRecording: Grant, calendar: Grant, location: Grant,
                       bluetooth: Grant) -> String {
        [("Accessibility", accessibility), ("Screen Recording", screenRecording), ("Calendar", calendar),
         ("Location", location), ("Bluetooth", bluetooth)]
            .map { "\($0.0): \($0.1.rawValue)" }.joined(separator: " · ")
    }
}
