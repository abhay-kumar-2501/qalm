import SwiftUI

/// A segmented horizontal bar (spec 5.6): 20 segments, 3 pt wide with 1 pt gaps (79 pt in all),
/// 8 pt tall. For levels such as volume, brightness and memory. One accessibility element.
public struct HUDBarGauge: View {
    public static let segmentCount = 20
    public static let segmentWidth: CGFloat = 3
    public static let segmentGap: CGFloat = 1
    public static let height: CGFloat = 8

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

    /// How many of `count` segments are lit for `level`: clamped to 0...1, rounded to nearest
    /// (NaN counts as 0).
    public static func litSegments(level: Double, count: Int = segmentCount) -> Int {
        guard level.isFinite, count > 0 else { return 0 }
        let clamped = min(max(level, 0), 1)
        return Int((clamped * Double(count)).rounded())
    }

    public static let totalWidth: CGFloat =
        CGFloat(segmentCount) * segmentWidth + CGFloat(segmentCount - 1) * segmentGap

    public var body: some View {
        let lit = Self.litSegments(level: level)
        let a11y = rendering.accessibility
        HStack(spacing: Self.segmentGap) {
            ForEach(0..<Self.segmentCount, id: \.self) { index in
                Rectangle()
                    .fill(index < lit ? tint.color : HUDColor.divider(a11y))
                    .frame(width: Self.segmentWidth, height: Self.height)
            }
        }
        .animation(HUDMotion.resolved(.value, for: a11y), value: lit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spokenValue ?? "\(Int((min(max(level.isFinite ? level : 0, 0), 1) * 100).rounded())) percent")
    }
}
