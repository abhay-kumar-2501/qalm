import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import QalmCore

/// Holds qalm's keep-awake power assertions (spec 10.2). Assertions, not settings: the kernel
/// drops them if the process dies.
@MainActor protocol PowerAssertionHolding: AnyObject {
    /// Holds `PreventUserIdleSystemSleep`, plus `PreventUserIdleDisplaySleep` when `display` is
    /// true (released when false). Calling it again switches the display part without letting go
    /// of the system part. False on failure, with nothing held.
    func acquire(display: Bool, reason: String) -> Bool
    func release()
    var isHeld: Bool { get }
}

/// The two IOKit calls the assertion holder needs, so tests can stand in for the kernel.
@MainActor protocol PowerAssertionAPI: AnyObject {
    /// The new assertion's ID, or nil when macOS refuses it.
    func create(type: String, name: String) -> UInt32?
    func release(_ id: UInt32)
}

@MainActor final class IOKitPowerAssertionAPI: PowerAssertionAPI {
    init() {}

    func create(type: String, name: String) -> UInt32? {
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 name as CFString, &id)
        return result == kIOReturnSuccess ? id : nil
    }

    func release(_ id: UInt32) {
        IOPMAssertionRelease(id)
    }
}

/// Keeps the IDs of the assertions it created until it releases them (an assertion lives until
/// its ID is released, so the IDs must outlive the call that made them).
@MainActor final class IOPMPowerAssertion: PowerAssertionHolding {
    static let systemType = kIOPMAssertionTypePreventUserIdleSystemSleep as String
    static let displayType = kIOPMAssertionTypePreventUserIdleDisplaySleep as String

    private let api: any PowerAssertionAPI
    private var systemID: UInt32?
    private var displayID: UInt32?

    init(api: any PowerAssertionAPI = IOKitPowerAssertionAPI()) {
        self.api = api
    }

    var isHeld: Bool { systemID != nil || displayID != nil }
    var holdsDisplay: Bool { displayID != nil }

    func acquire(display: Bool, reason: String) -> Bool {
        if systemID == nil {
            guard let id = api.create(type: Self.systemType, name: reason) else {
                release()
                return false
            }
            systemID = id
        }
        if display, displayID == nil {
            guard let id = api.create(type: Self.displayType, name: reason) else {
                release()
                return false
            }
            displayID = id
        } else if !display, let id = displayID {
            api.release(id)
            displayID = nil
        }
        return true
    }

    func release() {
        if let id = displayID { api.release(id) }
        if let id = systemID { api.release(id) }
        displayID = nil
        systemID = nil
    }
}

/// Battery charge and power source, notification-driven, for the keep-awake battery floor.
@MainActor protocol BatteryMonitoring: AnyObject {
    var isOnBattery: Bool { get }
    /// 0...100, nil without a battery.
    var percent: Int? { get }
    /// Called on every power-source or charge change while the token lives.
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken
}

/// Source from `context.power` (notification-driven); charge from an
/// `IOPSNotificationCreateRunLoopSource`, installed only while somebody observes (that is,
/// only while keep-awake is held). No polling timer.
@MainActor final class LiveBatteryMonitor: BatteryMonitoring {
    private let power: any PowerStateProviding
    private var handlers: [UInt64: @MainActor () -> Void] = [:]
    private var nextID: UInt64 = 0
    private var powerToken: ObservationToken?
    private var chargeNotification: PowerSourceNotification?

    init(power: any PowerStateProviding) { self.power = power }

    var isOnBattery: Bool { power.source == .battery }

    var percent: Int? { Self.readPercent() }

    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        nextID += 1
        let id = nextID
        handlers[id] = onChange
        if handlers.count == 1 { install() }
        return ObservationToken { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.remove(id) }
            } else {
                Task { @MainActor in self?.remove(id) }
            }
        }
    }

    private func remove(_ id: UInt64) {
        guard handlers.removeValue(forKey: id) != nil, handlers.isEmpty else { return }
        uninstall()
    }

    fileprivate func changed() {
        handlers.values.forEach { $0() }
    }

    private func install() {
        powerToken = power.observe { [weak self] in self?.changed() }
        chargeNotification = PowerSourceNotification { [weak self] in self?.changed() }
    }

    private func uninstall() {
        powerToken?.cancel()
        powerToken = nil
        chargeNotification = nil
    }

    private static func readPercent() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (description[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return Int((Double(current) / Double(max) * 100).rounded())
        }
        return nil
    }
}
