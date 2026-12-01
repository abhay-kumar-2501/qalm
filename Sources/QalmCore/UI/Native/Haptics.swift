import AppKit

/// Trackpad feedback (design spec 2.5) through the public `NSHapticFeedbackManager`; only felt
/// while a finger is on a Force Touch trackpad. Off when `appearance.haptics` is off (the shell
/// keeps `isEnabled` in step with the setting).
@MainActor public enum Haptics {
    public enum Kind: Sendable { case alignment, levelChange, generic }

    /// Mirrors `appearance.haptics`; set by the shell.
    public static var isEnabled = true
    /// Ticks fired (tests and Diagnostics).
    public private(set) static var tickCount = 0

    public static func tick(_ kind: Kind) {
        guard isEnabled else { return }
        tickCount += 1
        let pattern: NSHapticFeedbackManager.FeedbackPattern = switch kind {
        case .alignment: .alignment
        case .levelChange: .levelChange
        case .generic: .generic
        }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}
