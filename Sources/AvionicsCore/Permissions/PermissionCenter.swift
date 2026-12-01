import AppKit
import ApplicationServices
import Contacts
import CoreBluetooth
import CoreGraphics
import CoreLocation
import EventKit

public enum Permission: String, Sendable, CaseIterable {
    case accessibility            // AXIsProcessTrusted
    case screenRecording          // CGPreflightScreenCaptureAccess
    case automationSystemEvents   // dark mode toggle
    case automationFinder         // empty Trash
    case automationNotes          // create_note tool
    // v2 (spec 3.2, 11.3). Each is asked only when the user switches on what needs it (C14).
    case calendar          // EKEventStore.requestFullAccessToEvents
    case bluetooth         // IOBluetooth / CoreBluetooth authorization
    case location          // CLLocationManager; only to read the Wi-Fi network name
    case reminders         // EKEventStore.requestFullAccessToReminders (Autopilot)
    case contacts          // CNContactStore (Autopilot, optional)

    /// Bundle ID of the Apple-event target for the automation permissions.
    public var automationTargetBundleID: String? {
        switch self {
        case .automationSystemEvents: return "com.apple.systemevents"
        case .automationFinder: return "com.apple.finder"
        case .automationNotes: return "com.apple.Notes"
        default: return nil
        }
    }
}

public enum PermissionStatus: Sendable { case granted, denied, notDetermined }

@MainActor public protocol PermissionChecking: AnyObject {
    func status(_ permission: Permission) -> PermissionStatus
    /// Triggers the system prompt where one exists; otherwise opens the right Settings pane.
    func request(_ permission: Permission)
    func openSystemSettings(for permission: Permission)
    /// Polls once per second, only while at least one observer is attached (onboarding, Settings).
    /// Only Accessibility and Screen Recording are polled; Automation is checked on demand.
    func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken
}

/// Status, prompts and Settings deep links for the permissions Avionics uses.
///
/// Status meanings: Accessibility and Screen Recording report `.granted` or `.denied` (macOS
/// gives no "not asked yet" for them). Automation reports `.notDetermined` when the user has not
/// been asked yet or the target app is not running.
@MainActor public final class PermissionCenter: PermissionChecking {
    private let observers = ObserverList<(Permission, PermissionStatus) -> Void>()
    private var pollTimer: Timer?
    private var lastStatus: [Permission: PermissionStatus] = [:]

    public init() {
        observers.onCountChange = { [weak self] count in self?.updatePolling(observerCount: count) }
    }

    public func status(_ permission: Permission) -> PermissionStatus {
        switch permission {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .denied
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .denied
        case .automationSystemEvents, .automationFinder, .automationNotes:
            guard let bundleID = permission.automationTargetBundleID else { return .notDetermined }
            return Self.automationStatus(bundleID: bundleID, askUserIfNeeded: false)
        case .calendar:
            return Self.map(EKEventStore.authorizationStatus(for: .event))
        case .reminders:
            return Self.map(EKEventStore.authorizationStatus(for: .reminder))
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .authorized, .limited: return .granted
            case .denied, .restricted: return .denied
            case .notDetermined: return .notDetermined
            @unknown default: return .notDetermined
            }
        case .bluetooth:
            switch CBManager.authorization {
            case .allowedAlways: return .granted
            case .denied, .restricted: return .denied
            case .notDetermined: return .notDetermined
            @unknown default: return .notDetermined
            }
        case .location:
            switch locationManager.authorizationStatus {
            case .authorizedAlways: return .granted
            case .denied, .restricted: return .denied
            case .notDetermined: return .notDetermined
            @unknown default: return .notDetermined
            }
        }
    }

    private static func map(_ status: EKAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .fullAccess: return .granted
        case .denied, .restricted, .writeOnly: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    private lazy var locationManager = CLLocationManager()
    private var eventStore: EKEventStore?
    private var bluetoothManager: CBCentralManager?

    /// Tells observers the status of `permission` after an asynchronous request finished.
    private func requestFinished(_ permission: Permission) {
        let now = status(permission)
        observers.all.forEach { $0(permission, now) }
    }

    public func request(_ permission: Permission) {
        switch permission {
        case .accessibility:
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) { openSystemSettings(for: .accessibility) }
        case .screenRecording:
            if !CGRequestScreenCaptureAccess() { openSystemSettings(for: .screenRecording) }
        case .automationSystemEvents, .automationFinder, .automationNotes:
            guard let bundleID = permission.automationTargetBundleID else { return }
            // The consent prompt blocks the calling thread until the user answers, so ask off the
            // main thread. The target must be running for macOS to show the prompt.
            Task.detached(priority: .userInitiated) {
                let result = Self.automationStatus(bundleID: bundleID, askUserIfNeeded: true)
                if result != .granted {
                    await MainActor.run { self.openSystemSettings(for: permission) }
                }
            }
        case .calendar, .reminders:
            guard status(permission) == .notDetermined else { openSystemSettings(for: permission); return }
            let store = eventStore ?? EKEventStore()
            eventStore = store
            let done: @Sendable (Bool, (any Error)?) -> Void = { _, _ in
                Task { @MainActor in self.requestFinished(permission) }
            }
            if permission == .calendar {
                store.requestFullAccessToEvents(completion: done)
            } else {
                store.requestFullAccessToReminders(completion: done)
            }
        case .contacts:
            guard status(.contacts) == .notDetermined else { openSystemSettings(for: .contacts); return }
            CNContactStore().requestAccess(for: .contacts) { _, _ in
                Task { @MainActor in self.requestFinished(.contacts) }
            }
        case .bluetooth:
            guard status(.bluetooth) == .notDetermined else { openSystemSettings(for: .bluetooth); return }
            // Creating a central manager is what makes macOS ask. Kept until the app quits.
            if bluetoothManager == nil { bluetoothManager = CBCentralManager(delegate: nil, queue: nil) }
        case .location:
            guard status(.location) == .notDetermined else { openSystemSettings(for: .location); return }
            locationManager.requestWhenInUseAuthorization()
        }
    }

    public func openSystemSettings(for permission: Permission) {
        let anchor: String
        switch permission {
        case .accessibility: anchor = "Privacy_Accessibility"
        case .screenRecording: anchor = "Privacy_ScreenCapture"
        case .automationSystemEvents, .automationFinder, .automationNotes: anchor = "Privacy_Automation"
        case .calendar: anchor = "Privacy_Calendars"
        case .reminders: anchor = "Privacy_Reminders"
        case .contacts: anchor = "Privacy_Contacts"
        case .bluetooth: anchor = "Privacy_Bluetooth"
        case .location: anchor = "Privacy_LocationServices"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    public func observe(_ onChange: @escaping @MainActor (Permission, PermissionStatus) -> Void) -> ObservationToken {
        observers.add(onChange)
    }

    // MARK: Polling (only while observed)

    private func updatePolling(observerCount: Int) {
        if observerCount > 0, pollTimer == nil {
            for p in Self.polled { lastStatus[p] = status(p) }
            pollTimer = ActiveTimers.schedule(interval: 1.0, tolerance: 0.2) { [weak self] in self?.poll() }
        } else if observerCount == 0 {
            ActiveTimers.invalidate(pollTimer)
            pollTimer = nil
        }
    }

    /// Permissions whose status is polled while observed. Automation is left out: each check is
    /// a TCC round trip through the Apple Event Manager (measured at integration: one
    /// `AEDeterminePermissionToAutomateTarget` per second while onboarding was open), and no UI
    /// shows it live; actions check it when they run.
    static let polled: [Permission] = [.accessibility, .screenRecording]

    private func poll() {
        for p in Self.polled {
            let now = status(p)
            if lastStatus[p] != now {
                lastStatus[p] = now
                observers.all.forEach { $0(p, now) }
            }
        }
    }

    // MARK: Automation

    private nonisolated static func automationStatus(bundleID: String, askUserIfNeeded: Bool) -> PermissionStatus {
        var target = AEAddressDesc()
        let created = bundleID.withCString { ptr -> OSErr in
            AECreateDesc(DescType(typeApplicationBundleID), ptr, strlen(ptr), &target)
        }
        guard created == noErr else { return .notDetermined }
        defer { AEDisposeDesc(&target) }
        let status = AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard),
                                                           AEEventID(typeWildCard), askUserIfNeeded)
        switch status {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        default: return .notDetermined   // errAEEventWouldRequireUserConsent, procNotFound, ...
        }
    }
}
