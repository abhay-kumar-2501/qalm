import AppKit
import Foundation
import QalmCore

/// The frontmost app and the running regular apps (spec 4.5 "Apps", class P). Event-driven:
/// `NSWorkspace.didActivateApplicationNotification`, `didLaunchApplicationNotification` and
/// `didTerminateApplicationNotification`. No timer.
final class SystemAppsProbe: SensorProbe, @unchecked Sendable {
    static let id = "system.apps"
    static let isUndocumented = false
    static let title = "Frontmost and running apps"
    static let metricIDs: [MetricID] = ["system.frontmostApp", "system.runningApps"]

    private let observers = ObserverBag()
    var hasEvents: Bool { true }
    /// The first NSWorkspace use measured 75 ms (it loads AppKit state); a few ms afterwards.
    var budget: TimeInterval { 0.2 }

    func discover() -> [MetricDescriptor] {
        [
            .leaf("system.frontmostApp", "Frontmost app", short: "FRNT", unit: .none,
                  source: .publicAPI("NSWorkspace.didActivateApplicationNotification"), maxDemand: .event,
                  note: "Name and bundle ID"),
            .leaf("system.runningApps", "Running apps", short: "APPS", unit: .none,
                  source: .publicAPI("NSWorkspace.runningApplications"), maxDemand: .event,
                  note: "Count and names of regular (Dock) apps"),
        ]
    }

    func sample() -> [MetricReading] {
        Self.frontmostReadings() + Self.runningReadings(excluding: nil)
    }

    // MARK: Formatting (pure)

    /// "Safari (com.apple.Safari)"; the bundle ID is left out for an unbundled process.
    static func frontmostText(name: String?, bundleID: String?) -> String {
        let n = (name?.isEmpty == false) ? name! : "Unknown"
        guard let bundleID, !bundleID.isEmpty else { return n }
        return "\(n) (\(bundleID))"
    }

    /// "3 apps: Finder, Mail, Safari" (sorted, at most 25 names then "+N more").
    static func runningText(names: [String], limit: Int = 25) -> String {
        let sorted = names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        guard !sorted.isEmpty else { return "0 apps" }
        let shown = sorted.prefix(limit).joined(separator: ", ")
        let extra = sorted.count > limit ? ", +\(sorted.count - limit) more" : ""
        return "\(sorted.count) app\(sorted.count == 1 ? "" : "s"): \(shown)\(extra)"
    }

    // MARK: Reads

    static func frontmostReadings(app: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) -> [MetricReading] {
        guard let app else { return [] }
        return [.text("system.frontmostApp", frontmostText(name: app.localizedName, bundleID: app.bundleIdentifier))]
    }

    /// `excluding` is the pid that just terminated: it can still be listed while the notification runs.
    static func runningReadings(excluding pid: pid_t?) -> [MetricReading] {
        let names = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != pid }
            .compactMap(\.localizedName)
        return [.text("system.runningApps", runningText(names: names))]
    }

    // MARK: Events

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        let center = NSWorkspace.shared.notificationCenter
        observers.add(center, NSWorkspace.didActivateApplicationNotification) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            emit(Self.frontmostReadings(app: app ?? NSWorkspace.shared.frontmostApplication))
        }
        observers.add(center, NSWorkspace.didLaunchApplicationNotification) { _ in
            emit(Self.runningReadings(excluding: nil))
        }
        observers.add(center, NSWorkspace.didTerminateApplicationNotification) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            emit(Self.runningReadings(excluding: app?.processIdentifier))
        }
    }

    func stopEvents() { observers.removeAll() }
}
