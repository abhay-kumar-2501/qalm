import Foundation
import Observation

/// Counts flips of each `feature.<id>.enabled` switch. A Settings pane keyed on its count is
/// rebuilt when its switch flips, so it never keeps a store or engine from before the flip.
@MainActor @Observable public final class FeatureSwitchWatcher {
    public private(set) var revisions: [FeatureID: Int] = [:]
    @ObservationIgnored private var tokens: [ObservationToken] = []

    public init(settings: any SettingsStoring) {
        for id in FeatureID.allCases {
            tokens.append(settings.observe(.featureEnabled(id)) { [weak self] _ in
                self?.revisions[id, default: 0] += 1
            })
        }
    }

    public func revision(_ id: FeatureID) -> Int { revisions[id, default: 0] }
}

/// A feature that can say it holds work the user would lose when it is switched off
/// (for example an open chat).
@MainActor public protocol HasUnsavedWork: AnyObject {
    /// Plain-language description of what would be lost, or nil when nothing would.
    var unsavedWorkDescription: String? { get }
}
