import Foundation
import IOKit.ps
import QalmCore

/// Fewer task slots while the Mac is short of power, cool or memory (Phase 4 §4.4), with the
/// reason in words for the task row.
public struct GovernorLimit: Sendable, Equatable {
    public var slots: Int, reason: AutopilotHoldReason, detail: String
}

/// Observes only between `start` and `stop`, which the engine calls with its first live task and
/// after its last, so an idle Autopilot has no observer.
@MainActor public protocol GovernorSensing: AnyObject {
    var limit: GovernorLimit? { get }
    func start(onChange: @escaping @MainActor () -> Void)
    func stop()
}

@MainActor public final class Governor: GovernorSensing {
    private let power: any PowerStateProviding
    private let batteryPercent: @MainActor () -> Int?
    private var token: ObservationToken?
    private var memory: (any DispatchSourceMemoryPressure)?
    private var memoryLevel: DispatchSource.MemoryPressureEvent = .normal

    public init(power: any PowerStateProviding, batteryPercent: @escaping @MainActor () -> Int? = Governor.liveBatteryPercent) {
        self.power = power
        self.batteryPercent = batteryPercent
    }

    /// The battery is read when asked (at a step boundary), not polled. Critical holds every task.
    public var limit: GovernorLimit? {
        let (thermal, mem) = (power.thermalState, memoryLevel)
        let hit: (Int, AutopilotHoldReason, String)? =
            thermal == .critical ? (0, .thermal, "Mac is very hot")
            : mem.contains(.critical) ? (0, .thermal, "memory is very low")
            : thermal == .serious ? (1, .thermal, "Mac is hot")
            : mem.contains(.warning) ? (1, .thermal, "memory pressure")
            : power.isLowPowerMode ? (1, .battery, "Low Power Mode")
            : power.source == .battery && (batteryPercent() ?? 100) < 20 ? (1, .battery, "battery under 20%") : nil
        return hit.map { GovernorLimit(slots: $0.0, reason: $0.1, detail: $0.2) }
    }

    public func start(onChange: @escaping @MainActor () -> Void) {
        guard token == nil else { return }
        token = power.observe(onChange)
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            MainActor.assumeIsolated {
                guard let self, let source else { return }
                self.memoryLevel = source.data
                onChange()
            }
        }
        source.resume()
        memory = source
    }

    public func stop() {
        token = nil
        memory?.cancel()
        memory = nil
        memoryLevel = .normal
    }

    public nonisolated static func liveBatteryPercent() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let first = (IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef])?.first,
              let d = IOPSGetPowerSourceDescription(info, first)?.takeUnretainedValue() as? [String: Any],
              let now = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { return nil }
        return now * 100 / max
    }
}
