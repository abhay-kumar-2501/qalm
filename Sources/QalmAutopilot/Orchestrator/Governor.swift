import Foundation
import IOKit.ps
import QalmCore

/// Fewer task slots while the Mac is short of power, cool or memory (§4.4), the reason in words.
public struct GovernorLimit: Sendable, Equatable {
    public var slots: Int, reason: AutopilotHoldReason, detail: String
}

/// Observes only between `start` and `stop` (first live task to last), so idle has no observer.
@MainActor public protocol GovernorSensing: AnyObject {
    var limit: GovernorLimit? { get }
    func start(onChange: @escaping @MainActor () -> Void)
    func stop()
}

@MainActor public final class Governor: GovernorSensing {
    private let power: any PowerStateProviding
    private let batteryPercent: @MainActor () -> Int?
    private let wake: @Sendable (Duration) async throws -> Void
    private var token: ObservationToken?
    private var memory: (any DispatchSourceMemoryPressure)?
    private var memoryLevel: DispatchSource.MemoryPressureEvent = .normal
    private var onChange: (@MainActor () -> Void)?
    /// A 0-slot limit, kept until clear for 30 s (one cancellable one-shot); battery is read when asked.
    private var critical: GovernorLimit?
    private var clearing: Task<Void, Never>?
    public init(power: any PowerStateProviding, batteryPercent: @escaping @MainActor () -> Int? = Governor.liveBatteryPercent,
                wake: @escaping @Sendable (Duration) async throws -> Void) {
        self.power = power
        self.batteryPercent = batteryPercent
        self.wake = wake
    }
    public var limit: GovernorLimit? { critical ?? current }
    private var current: GovernorLimit? {
        let (thermal, mem) = (power.thermalState, memoryLevel)
        let hit: (Int, AutopilotHoldReason, String)? =
            thermal == .critical ? (0, .thermal, "Mac is too hot")
            : mem.contains(.critical) ? (0, .thermal, "memory is very low")
            : thermal == .serious ? (1, .thermal, "Mac is hot")
            : mem.contains(.warning) ? (1, .thermal, "memory pressure")
            : power.isLowPowerMode ? (1, .battery, "Low Power Mode")
            : power.source == .battery && (batteryPercent() ?? 100) < 20 ? (1, .battery, "battery under 20%") : nil
        return hit.map { GovernorLimit(slots: $0.0, reason: $0.1, detail: $0.2) }
    }
    private func changed() {
        if let now = current, now.slots == 0 {
            critical = now
            clearing?.cancel()
            clearing = nil
        } else if critical != nil, clearing == nil {
            clearing = Task { [weak self, wake] in
                guard (try? await wake(.seconds(30))) != nil, let self, !Task.isCancelled else { return }
                self.critical = nil
                self.clearing = nil
                self.onChange?()
            }
        }
        onChange?()
    }
    public func start(onChange: @escaping @MainActor () -> Void) {
        guard token == nil else { return }
        self.onChange = onChange
        token = power.observe { [weak self] in self?.changed() }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            MainActor.assumeIsolated {
                guard let self, let source else { return }
                self.memoryLevel = source.data
                self.changed()
            }
        }
        source.resume()
        memory = source
        if current?.slots == 0 { critical = current }
    }
    public func stop() {
        token = nil
        memory?.cancel()
        memory = nil
        memoryLevel = .normal
        clearing?.cancel()
        clearing = nil
        critical = nil
        onChange = nil
    }
    public nonisolated static func liveBatteryPercent() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let first = (IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef])?.first,
              let d = IOPSGetPowerSourceDescription(info, first)?.takeUnretainedValue() as? [String: Any],
              let now = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { return nil }
        return now * 100 / max
    }
}
