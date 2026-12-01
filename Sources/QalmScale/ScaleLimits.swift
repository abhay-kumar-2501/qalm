import Foundation

/// The honest limits of spec 9.6. One source for the panel's "About this scale" popover, the
/// Settings pane and onboarding (which reads `ScaleLimits.points`).
public enum ScaleLimits {
    public static let title = "A novelty, not an instrument"

    public static let points: [String] = [
        "Not for trade, postage, medication, food allergies or anything where a wrong number matters.",
        "Your finger is part of the measurement. Its force wanders by a few grams: expect about ±2 g on light objects and ±5% on heavier ones after calibration, and worse without. The panel shows its own estimate from the calibration.",
        "Range: about 5 g to a few hundred grams. Above the limit it reads OVER RANGE. Never put more than about 500 g, anything wet, sharp or hot on the trackpad, and never press on it to test a heavy reading.",
        "Metal objects may register as touches; put a sheet of paper under them.",
        "It uses an undocumented macOS interface that an update can break. Then the scale says so and becomes a relative pressure meter.",
        "A resting finger moves the pointer and a heavy object can click. The panel swallows clicks inside its landing zone and warns you when the pointer leaves it.",
    ]

    public static var summary: String { points.joined(separator: " ") }
}
