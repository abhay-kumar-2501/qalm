import SwiftUI

/// A number that rolls to its new value: monospaced digits and a numeric content transition
/// (`.snappy`, 0.18 s), instant under Reduce Motion.
struct RollingNumber: View {
    var text: String
    var value: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ text: String, value: Double) {
        self.text = text
        self.value = value
    }

    var body: some View {
        Text(text)
            .monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText(value: value))
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: value)
    }
}
