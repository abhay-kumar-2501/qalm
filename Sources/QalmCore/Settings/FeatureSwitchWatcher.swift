import Foundation
import Observation

/// Counts flips of each `feature.<id>.enabled` switch. A Settings pane keyed on its count is
/// rebuilt when its switch flips, so it never keeps a store or engine from before the flip.
/// Each feature has its own counter, so a pane watches only its own switch.
@MainActor public final class FeatureSwitchWatcher {
    @MainActor @Observable final class Counter {
        var value = 0
    }

    private let counters: [FeatureID: Counter]
    private var tokens: [ObservationToken] = []

    public init(settings: any SettingsStoring) {
        var made: [FeatureID: Counter] = [:]
        for id in FeatureID.allCases { made[id] = Counter() }
        counters = made
        for id in FeatureID.allCases {
            let counter = made[id]!
            tokens.append(settings.observe(.featureEnabled(id)) { _ in counter.value += 1 })
        }
    }

    /// Reading this inside a SwiftUI body subscribes that view to this feature's switch only.
    public func revision(_ id: FeatureID) -> Int { counters[id]?.value ?? 0 }
}

/// Builds each feature's settings pane once per switch flip instead of on every render.
@MainActor public final class FeaturePaneHost<Pane> {
    private let watcher: FeatureSwitchWatcher
    private let make: (FeatureID) -> Pane?
    private var cache: [FeatureID: (revision: Int, pane: Pane?)] = [:]
    public private(set) var buildCount = 0

    public init(watcher: FeatureSwitchWatcher, make: @escaping (FeatureID) -> Pane?) {
        self.watcher = watcher
        self.make = make
    }

    public func pane(for id: FeatureID) -> Pane? {
        let revision = watcher.revision(id)
        if let hit = cache[id], hit.revision == revision { return hit.pane }
        buildCount += 1
        let pane = make(id)
        cache[id] = (revision, pane)
        return pane
    }
}

/// A feature that can say it holds work the user would lose when it is switched off
/// (for example an open chat).
@MainActor public protocol HasUnsavedWork: AnyObject {
    /// Plain-language description of what would be lost, or nil when nothing would.
    var unsavedWorkDescription: String? { get }
}
