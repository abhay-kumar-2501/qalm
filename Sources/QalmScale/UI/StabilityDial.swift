import QalmCore
import SwiftUI

/// The stability dial (design spec 1.3): a 240° track whose left half is the stable zone, a needle
/// on a log scale of noise ÷ limit, an outer ring for settle progress, and σ / limit in the
/// centre. One accessibility element; the hero already speaks the reading.
struct StabilityDial: View {
    var noise: Double
    var limit: Double
    var settleProgress: Double
    var isStable: Bool
    /// Bumped each time the reading enters `stable`: shows the seal once, with one bounce.
    var stableCount: Int
    /// False with no contact, paused or over range: the needle rests and the centre shows dashes.
    var isActive = true
    var unit: String = "g"
    var diameter: CGFloat = 92

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var showsSeal = false

    private var radius: CGFloat { diameter / 2 }
    private var trackWidth: CGFloat { (diameter > 70 ? 5 : 4) * (contrast == .increased ? 1.5 : 1) }
    private var compact: Bool { diameter < 80 }

    var body: some View {
        let angle = StabilityDialMath.angle(noise: noise, limit: limit)
        ZStack {
            // Settle progress: the outermost ring.
            Circle()
                .trim(from: 0, to: min(max(settleProgress, 0), 1))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(1)
            // Stable zone: just outside the track, from −120° to 0°.
            Circle()
                .trim(from: 0, to: 1.0 / 3)
                .stroke(Color.green, style: StrokeStyle(lineWidth: 2, lineCap: .butt))
                .rotationEffect(.degrees(150))
                .padding(5)
            // The track.
            Circle()
                .trim(from: 0, to: 2.0 / 3)
                .stroke(.quaternary, style: StrokeStyle(lineWidth: trackWidth, lineCap: .round))
                .rotationEffect(.degrees(150))
                .padding(8 + trackWidth / 2)
            // The limit mark at 12 o'clock.
            Capsule()
                .fill(.secondary)
                .frame(width: 2, height: trackWidth + 4)
                .offset(y: -(radius - 8 - trackWidth / 2))
            // The needle.
            Needle(length: radius * 0.78)
                .stroke(isActive ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .shadow(color: .black.opacity(isActive ? 0.18 : 0), radius: 1, y: 1)
                .rotationEffect(.degrees(isActive ? angle : -StabilityDialMath.sweep / 2))
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: angle)
            Circle().fill(isActive ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary)).frame(width: 5, height: 5)
            centre
        }
        .frame(width: diameter, height: diameter)
        .task(id: stableCount) {
            guard stableCount > 0 else { return }
            showsSeal = true
            try? await Task.sleep(for: .seconds(1.2))      // one-shot, not a repeating timer
            showsSeal = false
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stability")
        .accessibilityValue(spokenValue)
    }

    @ViewBuilder private var centre: some View {
        if showsSeal && isStable {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: compact ? 18 : 24))
                .foregroundStyle(.green)
                .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : stableCount)
                .background(Circle().fill(.background).padding(-4))
        } else if !compact {
            // In the gap at the bottom of the track, where the needle never points.
            VStack(spacing: -1) {
                Text(isActive ? String(format: "σ %.2f %@", noise, unit) : "σ --")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.primary)
                Text(isActive ? String(format: "limit %.2f", limit) : "limit --")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(contrast == .increased ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
            }
            .frame(width: radius * 1.05)
            .offset(y: radius * 0.5)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }

    private var spokenValue: String {
        guard isActive else { return "No reading" }
        let state = isStable ? "stable" : (noise < limit ? "within the limit" : "too much movement")
        return String(format: "Noise %.2f %@, limit %.2f, %@", noise, unit, limit, state)
    }
}

/// A line from the centre straight up; rotated to point.
private struct Needle: Shape {
    var length: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        path.move(to: CGPoint(x: centre.x, y: centre.y + length * 0.18))
        path.addLine(to: CGPoint(x: centre.x, y: centre.y - length))
        return path
    }
}
