import SwiftUI

/// The static bezel of a dial: 60 minor ticks, 12 major ones and optional numerals, drawn once
/// by a `Canvas` (never inside a `TimelineView`). Decorative, so hidden from accessibility; the
/// instrument that owns it is the accessibility element.
struct DialFace: View {
    var tickCount = 60
    var majorEvery = 5
    /// Numerals clockwise from one step after 12, ending at 12 (`[5, 10, … 60]`). Empty: none.
    var numerals: [Int] = []
    /// Scales the numeral font (the stopwatch subdial uses larger numerals for its small size).
    var numeralScale: CGFloat = 1

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, size in
            let geometry = DialGeometry(radius: min(size.width, size.height) / 2,
                                        center: CGPoint(x: size.width / 2, y: size.height / 2))
            let increased = contrast == .increased
            let minorStyle: AnyShapeStyle = increased ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary)
            let majorStyle: AnyShapeStyle = increased ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
            var minor = Path()
            var major = Path()
            for tick in geometry.ticks(count: tickCount, majorEvery: majorEvery) {
                if tick.isMajor {
                    major.move(to: tick.outer)
                    major.addLine(to: tick.inner)
                } else {
                    minor.move(to: tick.outer)
                    minor.addLine(to: tick.inner)
                }
            }
            context.stroke(minor, with: .style(minorStyle), style: StrokeStyle(lineWidth: 1, lineCap: .round))
            context.stroke(major, with: .style(majorStyle), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            let fontSize = max(8, geometry.numeralFontSize * numeralScale)
            for numeral in geometry.numerals(numerals) {
                let text = Text(numeral.text)
                    .font(.system(size: fontSize, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(increased ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                context.draw(text, at: numeral.position, anchor: .center)
            }
        }
        .accessibilityHidden(true)
    }
}
