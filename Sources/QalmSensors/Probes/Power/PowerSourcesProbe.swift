import Foundation
import IOKit.ps
import QalmCore

/// Charge, charging state, time remaining, power source, adapter and Low Power Mode from the
/// public IOPowerSources API (spec 4.5 "Battery and power", class P). Event-driven through
/// `IOPSNotificationCreateRunLoopSource` and `NSProcessInfoPowerStateDidChange`; no timer needed.
/// The adapter's `SerialString` and the pack's "Hardware Serial Number" are never read.
final class PowerSourcesProbe: SensorProbe, @unchecked Sendable {
    static let id = "power.sources"
    static let isUndocumented = false
    /// `battery.chargeLimit` while Optimized Battery Charging is holding the charge (ChargeAdvisor reads it).
    static let chargeHoldText = "Holding (Optimized Charging)"
    static let title = "Battery charge and adapter (IOPowerSources)"
    static let metricIDs: [MetricID] = [
        "battery.percent", "battery.isCharging", "battery.timeRemaining", "power.source",
        "power.adapter.watts", "power.adapter.name", "power.adapter.contract", "battery.chargeLimit",
        "power.lowPowerMode",
    ]

    /// The system reads behind `sample()`. Injected so tests can record which thread each one runs on.
    struct Reads: Sendable {
        var battery: @Sendable () -> [String: Any]?
        var adapter: @Sendable () -> [String: Any]?
        var providing: @Sendable () -> String?
        var lowPower: @Sendable () -> Bool

        static let live = Reads(battery: { PowerSourcesProbe.batteryDescription() },
                                adapter: { PowerSourcesProbe.adapterDetails() },
                                providing: { PowerSourcesProbe.providingType() },
                                lowPower: { ProcessInfo.processInfo.isLowPowerModeEnabled })
    }

    private let reads: Reads
    /// Power-source events are sampled here, never on the main run loop that delivers them.
    private let queue = DispatchQueue(label: "qalm.sensors.power.sources", qos: .utility)
    /// One sample at a time, whether it comes from the hub's lane or from an event.
    private let sampleLock = NSLock()
    private let events = EventGate()
    private var runLoopSource: CFRunLoopSource?
    private var lowPowerObserver: (any NSObjectProtocol)?
    private var emitBox: Unmanaged<EmitBox>?

    var hasEvents: Bool { true }

    init(reads: Reads = .live) { self.reads = reads }

    func discover() -> [MetricDescriptor] {
        let src = MetricSource.publicAPI("IOPSCopyPowerSourcesInfo")
        let adapter = MetricSource.publicAPI("IOPSCopyExternalPowerAdapterDetails")
        var out: [MetricDescriptor] = []
        let hasBattery = Self.batteryDescription() != nil
        if hasBattery {
            out += [
                .leaf("battery.percent", "Battery charge", short: "BAT", unit: .percent, source: src, maxDemand: .event,
                      range: 0...100, warnBelow: 20, criticalBelow: 10, history: true),
                .leaf("battery.isCharging", "Charging", short: "CHG", unit: .none, source: src, maxDemand: .event),
                .leaf("battery.timeRemaining", "Time remaining", short: "TIME", unit: .seconds, source: src, maxDemand: .event,
                      note: "To full while charging, to empty on battery; \"Estimating…\" while macOS is still estimating"),
            ]
        }
        out += [
            .leaf("power.source", "Power source", short: "SRC", unit: .none, source: src, maxDemand: .event),
            .leaf("power.adapter.watts", "Adapter rating", short: "ADPT", unit: .watts, source: adapter, maxDemand: .event),
            .leaf("power.adapter.name", "Adapter", short: "ADPT", unit: .none, source: adapter, maxDemand: .event),
            .leaf("power.adapter.contract", "Adapter contract", short: "PD", unit: .none, source: adapter, maxDemand: .event,
                  note: "Negotiated USB-PD voltage and current"),
            .leaf("power.lowPowerMode", "Low Power Mode", short: "LPM", unit: .none,
                  source: .publicAPI("ProcessInfo.isLowPowerModeEnabled"), maxDemand: .event),
        ]
        return out
    }

    /// `battery.timeRemaining` while macOS is still estimating (a `.text` reading, never a number).
    static let timeRemainingEstimating = HUDFormat.estimatingText
    /// `battery.timeRemaining` on AC while not charging (held or full).
    static let timeRemainingNotCharging = "Not charging"

    func sample() -> [MetricReading] {
        sampleLock.withLock {
            Self.read(battery: reads.battery(), adapter: reads.adapter(),
                      providing: reads.providing(), lowPower: reads.lowPower())
        }
    }

    /// What the IOPS run-loop callback does: it arrives on the main run loop, so it only hops to the
    /// probe's queue, where the sample is taken.
    func powerSourcesChanged(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        guard let epoch = events.enqueue() else { return }   // one is already queued and will read the newest state
        queue.async { [self] in
            guard events.begin(epoch) else { return }        // stopped meanwhile: emit nothing
            emit(sample())
        }
    }

    /// Pure conversion from the IOPS dictionaries, unit-tested with recorded fixtures.
    static func read(battery: [String: Any]?, adapter: [String: Any]?, providing: String?, lowPower: Bool,
                     now: Date = Date()) -> [MetricReading] {
        var out: [MetricReading] = []
        if let b = battery {
            if let current = (b[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue,
               let max = (b[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue, max > 0 {
                out.append(.number("battery.percent", (current / max * 100).rounded(), at: now))
            }
            let charging = (b[kIOPSIsChargingKey] as? Bool) ?? false
            out.append(.flag("battery.isCharging", charging, at: now))
            // Minutes; -1 while estimating, 65535 unknown. Always emitted, so the hub never keeps
            // an earlier time (the old time to empty after plugging in): seconds when known, else
            // `timeRemainingEstimating` (on AC and not charging there is no time to show at all).
            let key = charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey
            if let minutes = (b[key] as? NSNumber)?.intValue, minutes > 0, minutes < 65535 {
                out.append(.number("battery.timeRemaining", Double(minutes * 60), at: now))
            } else if !charging, providing == kIOPMACPowerKey {
                out.append(.text("battery.timeRemaining", timeRemainingNotCharging, at: now))
            } else {
                out.append(.text("battery.timeRemaining", timeRemainingEstimating, at: now))
            }
            if let engaged = b["Optimized Battery Charging Engaged"] as? Bool {
                out.append(.text("battery.chargeLimit", engaged ? Self.chargeHoldText : "Not engaged", at: now))
            }
        }
        let source: String = switch providing {
        case kIOPMBatteryPowerKey: "Battery"
        case kIOPMACPowerKey: "AC"
        case kIOPMUPSPowerKey: "UPS"
        default: "Unknown"
        }
        out.append(.text("power.source", source, at: now))
        if let a = adapter, source == "AC" {
            if let watts = (a[kIOPSPowerAdapterWattsKey] as? NSNumber)?.doubleValue, watts > 0 {
                out.append(.number("power.adapter.watts", watts, at: now))
            }
            if let name = a["Name"] as? String ?? a["Description"] as? String {
                out.append(.text("power.adapter.name", name, at: now))
            }
            if let mv = (a["AdapterVoltage"] as? NSNumber)?.doubleValue, mv > 0,
               let ma = (a[kIOPSPowerAdapterCurrentKey] as? NSNumber)?.doubleValue, ma > 0 {
                out.append(.text("power.adapter.contract",
                                 String(format: "%.0f V / %.2f A", mv / 1000, ma / 1000), at: now))
            }
        }
        out.append(.flag("power.lowPowerMode", lowPower, at: now))
        return out
    }

    // MARK: Events

    private final class EmitBox {
        let emit: @Sendable ([MetricReading]) -> Void
        let probe: PowerSourcesProbe
        init(_ emit: @escaping @Sendable ([MetricReading]) -> Void, _ probe: PowerSourcesProbe) {
            self.emit = emit
            self.probe = probe
        }
    }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        stopEvents()  // a second start must not leak the first box or leave its source on the run loop
        let box = Unmanaged.passRetained(EmitBox(emit, self))
        emitBox = box
        if let rls = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let box = Unmanaged<EmitBox>.fromOpaque(context).takeUnretainedValue()
            box.probe.powerSourcesChanged(box.emit)
        }, box.toOpaque())?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), rls, .commonModes)
            runLoopSource = rls
        }
        lowPowerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: nil) { _ in
            emit([.flag("power.lowPowerMode", ProcessInfo.processInfo.isLowPowerModeEnabled)])
        }
    }

    func stopEvents() {
        events.stop()
        if let rls = runLoopSource {
            CFRunLoopSourceInvalidate(rls)  // thread-safe; no new callback after this
            runLoopSource = nil
        }
        if let observer = lowPowerObserver {
            NotificationCenter.default.removeObserver(observer)
            lowPowerObserver = nil
        }
        // The callback runs on the main run loop and may be mid-flight, so release the box on main,
        // after it has returned (same pattern as PowerSourceNotification).
        if let box = emitBox {
            emitBox = nil
            if Thread.isMainThread { box.release() } else { DispatchQueue.main.async { box.release() } }
        }
    }

    // MARK: Reads

    static func batteryDescription() -> [String: Any]? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            return d.filter { $0.key != kIOPSHardwareSerialNumberKey }
        }
        return nil
    }

    static func adapterDetails() -> [String: Any]? {
        guard let d = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] else { return nil }
        return d.filter { $0.key != "SerialString" && $0.key != "SerialNumber" }
    }

    static func providingType() -> String? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return nil }
        return IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?
    }
}
