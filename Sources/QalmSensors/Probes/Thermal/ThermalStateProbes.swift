import Foundation
import notify
import QalmCore

/// `ProcessInfo.thermalState` (spec 4.5 "Thermal", class P), event-driven.
final class ThermalStateProbe: SensorProbe, @unchecked Sendable {
    static let id = "thermal.state"
    static let isUndocumented = false
    static let title = "Thermal state (ProcessInfo)"
    static let metricIDs: [MetricID] = ["thermal.state"]

    private var observer: (any NSObjectProtocol)?
    var hasEvents: Bool { true }

    func discover() -> [MetricDescriptor] {
        [.leaf("thermal.state", "Thermal state", short: "THRM", unit: .none,
               source: .publicAPI("ProcessInfo.thermalState"), maxDemand: .event,
               note: "What macOS tells apps: nominal, fair, serious or critical")]
    }

    func sample() -> [MetricReading] {
        [.text("thermal.state", Self.text(ProcessInfo.processInfo.thermalState))]
    }

    static func text(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        observer = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { _ in
            emit([.text("thermal.state", Self.text(ProcessInfo.processInfo.thermalState))])
        }
    }

    func stopEvents() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}

/// The five-level thermal pressure from libnotify `com.apple.system.thermalpressurelevel`
/// (spec 4.5 "Thermal", class U per 0A: the notify name is not part of the documented API).
final class ThermalPressureProbe: SensorProbe, @unchecked Sendable {
    static let id = "thermal.pressure"
    static let isUndocumented = true
    static let title = "Thermal pressure (notify)"
    static let metricIDs: [MetricID] = ["thermal.pressure"]
    static let notifyName = "com.apple.system.thermalpressurelevel"

    private var checkToken: Int32 = NOTIFY_TOKEN_INVALID
    private var dispatchToken: Int32 = NOTIFY_TOKEN_INVALID
    var hasEvents: Bool { true }

    deinit {
        if checkToken != NOTIFY_TOKEN_INVALID { notify_cancel(checkToken) }
        if dispatchToken != NOTIFY_TOKEN_INVALID { notify_cancel(dispatchToken) }
    }

    func discover() -> [MetricDescriptor] {
        guard level() != nil else { return [] }
        return [.leaf("thermal.pressure", "Thermal pressure", short: "PRES", unit: .none,
                      source: .undocumentedKey("notify \(Self.notifyName)"), maxDemand: .event,
                      note: "Five levels (nominal, moderate, heavy, trapping, sleeping), finer than the thermal state")]
    }

    func sample() -> [MetricReading] {
        guard let level = level() else { return [] }
        return [.text("thermal.pressure", Self.text(level))]
    }

    private func level() -> UInt64? {
        if checkToken == NOTIFY_TOKEN_INVALID {
            var token: Int32 = NOTIFY_TOKEN_INVALID
            guard notify_register_check(Self.notifyName, &token) == NOTIFY_STATUS_OK else { return nil }
            checkToken = token
        }
        var state: UInt64 = 0
        guard notify_get_state(checkToken, &state) == NOTIFY_STATUS_OK else { return nil }
        return state
    }

    /// `OSThermalPressureLevel` on macOS: 0 nominal … 4 sleeping.
    static func text(_ level: UInt64) -> String {
        switch level {
        case 0: "Nominal"
        case 1: "Moderate"
        case 2: "Heavy"
        case 3: "Trapping"
        case 4: "Sleeping"
        default: "Level \(level)"
        }
    }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        guard dispatchToken == NOTIFY_TOKEN_INVALID else { return }
        var token: Int32 = NOTIFY_TOKEN_INVALID
        let status = notify_register_dispatch(Self.notifyName, &token, DispatchQueue.global(qos: .utility)) { token in
            var state: UInt64 = 0
            guard notify_get_state(token, &state) == NOTIFY_STATUS_OK else { return }
            emit([.text("thermal.pressure", ThermalPressureProbe.text(state))])
        }
        if status == NOTIFY_STATUS_OK { dispatchToken = token }
    }

    func stopEvents() {
        if dispatchToken != NOTIFY_TOKEN_INVALID { notify_cancel(dispatchToken) }
        dispatchToken = NOTIFY_TOKEN_INVALID
    }
}
