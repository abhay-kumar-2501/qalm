import SwiftUI

/// A level (spec 5.6, BRAND.md 10.8): one continuous capsule, 6 pt tall, filling on an `inset`
/// bed, with small ticks beneath at 0, 25, 50, 75 and 100%. No segments. For volume, brightness,
/// memory. The fill eases with `sweep`. One accessibility element.
public struct HUDBarGauge: View {
    public static let height: CGFloat = 6
    public static let tickLength: CGFloat = 3
    public static let tickGap: CGFloat = 3
    /// Tick positions along the bar, as fractions of its width.
    public static let tickStops: [Double] = [0, 0.25, 0.5, 0.75, 1]
    /// The bar's preferred width; it grows to fill what it is given.
    public static let totalWidth: CGFloat = 79

    // Kept for source compatibility with the segmented bar this replaces.
    public static let segmentCount = 20
    public static let segmentWidth: CGFloat = 3
    public static let segmentGap: CGFloat = 1

    /// 0...1, clamped.
    public var level: Double
    public var tint: HUDTint
    public var label: String
    public var spokenValue: String?
    @Environment(\.hudRendering) private var rendering

    public init(level: Double, tint: HUDTint = .accent, label: String = "Level", spokenValue: String? = nil) {
        self.level = level
        self.tint = tint
        self.label = label
        self.spokenValue = spokenValue
    }

    /// How many of `count` steps are reached for `level`: clamped to 0...1, rounded to nearest
    /// (NaN counts as 0).
    public static func litSegments(level: Double, count: Int = segmentCount) -> Int {
        guard level.isFinite, count > 0 else { return 0 }
        let clamped = min(max(level, 0), 1)
        return Int((clamped * Double(count)).rounded())
    }

    /// The level clamped to 0...1 (NaN is 0).
    public static func clamped(_ level: Double) -> Double { level.isFinite ? min(max(level, 0), 1) : 0 }

    public var body: some View {
        let a11y = rendering.accessibility
        let fraction = Self.clamped(level)
        VStack(spacing: Self.tickGap) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(HUDColor.inset)
                    Capsule().strokeBorder(a11y.increaseContrast ? HUDColor.hcLine : Color.clear, lineWidth: HUDMetrics.hairline)
                    Capsule()
                        .fill(tint.color)
                        .frame(width: max(Self.height, geo.size.width * fraction))
                        .opacity(fraction > 0 ? 1 : 0)
                }
            }
            .frame(height: Self.height)
            GeometryReader { geo in
                Path { p in
                    for stop in Self.tickStops {
                        let x = min(max(geo.size.width * stop, 0.5), geo.size.width - 0.5)
                        p.move(to: CGPoint(x: x, y: 0))
                        p.addLine(to: CGPoint(x: x, y: Self.tickLength))
                    }
                }
                .stroke(HUDColor.textTertiary, style: StrokeStyle(lineWidth: HUDMetrics.hairline, lineCap: .round))
            }
            .frame(height: Self.tickLength)
        }
        .frame(minWidth: Self.totalWidth)
        .animation(HUDMotion.resolved(.sweep, for: a11y), value: fraction)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spokenValue ?? "\(Int((fraction * 100).rounded())) percent")
    }
}
