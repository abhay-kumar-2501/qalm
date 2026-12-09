import Foundation

/// The honest limits (spec 9.6). One source for Settings > Scale and onboarding (which reads
/// `ScaleLimits.title` and `ScaleLimits.points`).
public enum ScaleLimits {
    public static let title = "A rough estimate, not an instrument"

    public static let points: [String] = [
        "Not for postage, medicine, trade or anything where a wrong number matters.",
        "Rest one fingertip on the empty trackpad, then set the item down beside it, near the middle. Your finger is part of the measurement: roughly ±5 g, best between 20 and 300 g. Less accurate near the edges.",
        "Nothing over 500 g, and nothing wet, sharp or hot on the trackpad. Never press down to test a reading.",
        "Calibrating once with coins of a known weight, such as US nickels, makes it more accurate on this Mac. Until then readings are marked ≈ and stop at 300 g.",
        "It uses an undocumented macOS interface that an update can break. Then the scale says so instead of showing a number.",
    ]
}
