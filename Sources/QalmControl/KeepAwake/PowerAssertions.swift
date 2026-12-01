import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import QalmCore

/// Holds at most one power assertion (spec 10.2). An assertion, not a setting: the kernel drops
/// it if the process dies.
@MainActor protocol PowerAssertionHolding: AnyObject {
    /// Takes `PreventUserIdleDisplaySleep` when `display` is true, else
    /// `PreventUserIdleSystemSleep`, replacing any assertion already held. False on failure.
    func acquire(display: Bool, reason: String) -> Bool
    func release()
    var isHeld: Bool { get }
}

@MainActor final class IOPMPowerAssertion: PowerAssertionHolding {
    private var assertionID: IOPMAssertionID?

    init() {}

    var isHeld: Bool { assertionID != nil }

    func acquire(display: Bool, reason: String) -> Bool {
        release()
        let type = display ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 reason as CFString, &id)
        guard result == kIOReturnSuccess else { return false }
        assertionID = id
        return true
    }

    func release() {
        guard let id = assertionID else { return }
        IOPMAssertionRelease(id)
        assertionID = nil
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
    private var runLoopSource: CFRunLoopSource?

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
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<LiveBatteryMonitor>.fromOpaque(context).takeUnretainedValue().changed()
            }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = source
        }
    }

    private func uninstall() {
        powerToken?.cancel()
        powerToken = nil
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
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
