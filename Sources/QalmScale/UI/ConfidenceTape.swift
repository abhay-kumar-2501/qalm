import QalmCore
import SwiftUI

/// The confidence tape (design spec 1.3): a gram scale scrolling under a fixed centre index, with
/// the calibration-based ± as the outer band and 2σ of the live signal as the inner band. One
/// `Canvas`, redrawn only when the reading publishes; hidden from VoiceOver (the hero speaks).
struct ConfidenceTape: View {
    var grams: Double
    var plusMinus: Double?
    var noise: Double
    var lockGrams: Double?
    var accent: Bool

    var body: some View {
        Canvas { context, size in
            let ppg = ConfidenceTapeGeometry.pointsPerGram(grams)
            let steps = ConfidenceTapeGeometry.steps(grams)
            let mid = size.width / 2
            let half = Double(mid / ppg) + steps.major
            let bandTop: CGFloat = 5
            let bandHeight = ConfidenceTapeGeometry.bandHeight

            // Bands, centred on the index.
            let outer = ConfidenceTapeGeometry.outerHalfWidth(plusMinus: plusMinus, pointsPerGram: ppg)
            if outer > 0 {
                let rect = CGRect(x: mid - outer, y: bandTop, width: outer * 2, height: bandHeight)
                context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(Color.accentColor.opacity(0.12)))
            }
            let inner = ConfidenceTapeGeometry.innerHalfWidth(noise: noise, pointsPerGram: ppg)
            if inner > 0.5 {
                let rect = CGRect(x: mid - inner, y: bandTop, width: inner * 2, height: bandHeight)
                context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(Color.accentColor.opacity(0.28)))
            }

            // Ticks and labels.
            for tick in ScaleTape.ticks(around: grams, halfSpan: half, minor: steps.minor, major: steps.major) {
                let x = ConfidenceTapeGeometry.x(of: tick.grams, centre: grams, width: size.width, pointsPerGram: ppg)
                let length: CGFloat = tick.major ? 11 : 6
                var path = Path()
                path.move(to: CGPoint(x: x, y: size.height - length))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path, with: tick.major ? .style(.secondary) : .style(.tertiary), lineWidth: 1)
                if tick.major, tick.grams >= 0 {
                    let label = Text(String(Int(tick.grams))).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    context.draw(label, at: CGPoint(x: x, y: size.height - length - 7))
                }
            }

            // Markers that scroll with the tape.
            let zeroX = ConfidenceTapeGeometry.x(of: 0, centre: grams, width: size.width, pointsPerGram: ppg)
            if zeroX > -20, zeroX < size.width + 20 {
                var mark = Path()
                mark.move(to: CGPoint(x: zeroX - 4, y: 1))
                mark.addLine(to: CGPoint(x: zeroX + 4, y: 1))
                mark.addLine(to: CGPoint(x: zeroX, y: 7))
                mark.closeSubpath()
                context.fill(mark, with: .style(.secondary))
                context.draw(Text("zero").font(.caption2).foregroundStyle(.tertiary),
                             at: CGPoint(x: zeroX + 6, y: 4), anchor: .leading)
            }
            if let lockGrams {
                let x = ConfidenceTapeGeometry.x(of: lockGrams, centre: grams, width: size.width, pointsPerGram: ppg)
                if x > 0, x < size.width {
                    context.draw(Image(systemName: "lock.fill"), at: CGPoint(x: x, y: bandTop + bandHeight / 2))
                }
            }

            // The fixed centre index.
            var index = Path()
            index.move(to: CGPoint(x: mid, y: 0))
            index.addLine(to: CGPoint(x: mid, y: size.height))
            context.stroke(index, with: .color(accent ? Color.accentColor : Color.accentColor.opacity(0.7)), lineWidth: 2)
        }
        .frame(height: ConfidenceTapeGeometry.size.height)
        .clipShape(RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
        .scaleCard(padding: 0)
        .accessibilityHidden(true)
    }
}

extension View {
    /// `.nativeCard()` plus the 1 pt separator stroke under Increase Contrast (spec 0.5).
    func scaleCard(padding: CGFloat = NativeMetrics.padding) -> some View {
        modifier(ScaleCardModifier(padding: padding))
    }
}

private struct ScaleCardModifier: ViewModifier {
    var padding: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .nativeCard(padding: padding)
            .overlay {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                }
            }
    }
}
