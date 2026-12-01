import Foundation
import IOKit
import IOKit.hid
import QalmCore

/// Lid state and angle (spec 4.5 "Input, lid and keyboard"), class U.
/// - `lid.closed`: `IOPMrootDomain` `AppleClamshellState`, event-driven through an
///   `IOServiceAddInterestNotification` on the root domain.
/// - `lid.angle`: the lid-angle HID sensor (Apple vendor, sensor page 0x20, orientation usage
///   0x8A, on the SPU), read as feature report 1. Undocumented report layout.
final class LidProbe: SensorProbe, @unchecked Sendable {
    static let id = "lid"
    static let isUndocumented = true
    static let title = "Lid state and angle (IOPMrootDomain, HID lid sensor)"
    static let metricIDs: [MetricID] = ["lid.closed", "lid.angle"]

    private var rootDomain: io_service_t = 0
    private let angleSensor = LidAngleSensor()
    private var events: LidEvents?
    var hasEvents: Bool { true }

    deinit {
        events?.stop()
        if rootDomain != 0 { IOObjectRelease(rootDomain) }
    }

    func discover() -> [MetricDescriptor] {
        var out: [MetricDescriptor] = []
        if rootDomain == 0 { rootDomain = IORegistry.first(className: "IOPMrootDomain") }
        if Self.clamshellClosed(rootDomain) != nil {
            out.append(.leaf("lid.closed", "Lid closed", short: "LID", unit: .none,
                             source: .undocumentedKey("IORegistry IOPMrootDomain.AppleClamshellState"), maxDemand: .event))
        }
        if angleSensor.open(), angleSensor.angle() != nil {
            out.append(.leaf("lid.angle", "Lid angle", short: "LID°", unit: .degrees,
                             source: .undocumentedKey("HID lid-angle sensor (page 0x20, usage 0x8A), feature report 1"),
                             maxDemand: .live, range: 0...180, digits: 0,
                             note: "Hinge angle from the lid sensor; the report layout is undocumented"))
        }
        return out
    }

    func sample() -> [MetricReading] {
        var out: [MetricReading] = []
        let now = Date()
        if let closed = Self.clamshellClosed(rootDomain) { out.append(.flag("lid.closed", closed, at: now)) }
        if let angle = angleSensor.angle() { out.append(.number("lid.angle", angle, at: now)) }
        return out
    }

    static func clamshellClosed(_ root: io_service_t) -> Bool? {
        guard root != 0 else { return nil }
        let v = IORegistry.property(root, "AppleClamshellState")
        if let b = v as? Bool { return b }
        return (v as? NSNumber).map { $0.intValue != 0 }
    }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        guard events == nil, rootDomain != 0 else { return }
        let e = LidEvents(emit: emit, initial: Self.clamshellClosed(rootDomain))
        if e.start(rootDomain) { events = e }
    }

    func stopEvents() {
        events?.stop()
        events = nil
    }
}

/// The root-domain interest notification. Callbacks arrive on a private serial queue; the last
/// state is kept there so `emit` fires only when the lid actually changes.
final class LidEvents: @unchecked Sendable {
    private let emit: @Sendable ([MetricReading]) -> Void
    private let queue = DispatchQueue(label: "qalm.sensors.lid")
    private var port: IONotificationPortRef?
    private var notification: io_object_t = 0
    private var last: Bool?
    private var retained: Unmanaged<LidEvents>?

    init(emit: @escaping @Sendable ([MetricReading]) -> Void, initial: Bool?) {
        self.emit = emit
        self.last = initial
    }

    func start(_ root: io_service_t) -> Bool {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return false }
        IONotificationPortSetDispatchQueue(port, queue)
        let me = Unmanaged.passRetained(self)
        var note: io_object_t = 0
        let kr = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { refcon, service, _, _ in
            guard let refcon else { return }
            Unmanaged<LidEvents>.fromOpaque(refcon).takeUnretainedValue().changed(service)
        }, me.toOpaque(), &note)
        guard kr == KERN_SUCCESS else {
            me.release()
            IONotificationPortDestroy(port)
            return false
        }
        self.port = port
        self.notification = note
        self.retained = me
        return true
    }

    /// Runs on `queue`.
    private func changed(_ service: io_service_t) {
        guard let closed = LidProbe.clamshellClosed(service), closed != last else { return }
        last = closed
        emit([.flag("lid.closed", closed)])
    }

    func stop() {
        queue.sync {
            if notification != 0 { IOObjectRelease(notification) }
            notification = 0
            if let port { IONotificationPortDestroy(port) }
            port = nil
        }
        retained?.release()
        retained = nil
    }
}
