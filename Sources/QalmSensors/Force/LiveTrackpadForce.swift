import Foundation
import QalmCore

/// The trackpad force stream (spec 3.3, 9) over the private MultitouchSupport path.
@MainActor final class LiveTrackpadForce: TrackpadForceProviding {
    private var enabled: Bool
    private let makeQuarantine: @Sendable () -> Quarantine?
    private(set) var subscriberCount = 0

    init(enabled: Bool, quarantine: @escaping @Sendable () -> Quarantine?) {
        self.enabled = enabled
        self.makeQuarantine = quarantine
    }

    var isAvailable: Bool { false }

    func start(_ onFrame: @escaping @MainActor (ForceFrame) -> Void) -> ObservationToken { ObservationToken {} }

    func setEnabled(_ on: Bool) { enabled = on }
    func stopAll() {}
}
