import SwiftUI

/// Reeds (spec 5.6): one thin vertical bar per CPU core, filled to its load over a `divider` track.
/// P-cores in `accent`, E-cores in `muted`, the two groups apart with a gap and, at full size,
/// `P` / `E` captions. The Island's default right-wing glyph is the `compact` style (ten reeds,
/// 10 pt tall). Bars change only when the loads do; nothing animates on its own. One
/// accessibility element.
public struct HUDCoreBars: View {
    public struct Style: Sendable, Equatable {
        public var barWidth: CGFloat
        public var gap: CGFloat
        public var height: CGFloat
        /// Between the P and E groups.
        public var groupGap: CGFloat
        public var showsCaptions: Bool

        public init(barWidth: CGFloat, gap: CGFloat, height: CGFloat, groupGap: CGFloat, showsCaptions: Bool) {
            self.barWidth = barWidth
            self.gap = gap
            self.height = height
            self.groupGap = groupGap
            self.showsCaptions = showsCaptions
        }

        /// The Island wing: 2 pt reeds, 10 pt tall, no captions.
        public static let compact = Style(barWidth: 2, gap: 1, height: 10, groupGap: 3, showsCaptions: false)
        /// Dashboard size: round-capped 4 pt reeds with captions.
        public static let full = Style(barWidth: 4, gap: 2, height: 40, groupGap: 8, showsCaptions: true)
    }

    /// Per-core load, 0...100 (non-finite counts as 0).
    public var loads: [Double]
    /// How many of `loads`, from the front, are performance cores. Nil: unknown, all `accent`
    /// and no grouping.
    public var performanceCores: Int?
    /// At most this many reeds (the first ones); nil shows every core.
    public var maxBars: Int?
    public var style: Style
    @Environment(\.hudRendering) private var rendering

    public init(loads: [Double], performanceCores: Int? = nil, maxBars: Int? = nil, style: Style = .full) {
        self.loads = loads
        self.performanceCores = performanceCores
        self.maxBars = maxBars
        self.style = style
    }

    /// Fill heights for `count` reeds of `height` (missing cores are empty). Pure.
    public static func heights(_ loads: [Double], count: Int, height: CGFloat) -> [CGFloat] {
        (0..<max(count, 0)).map { index in
            guard index < loads.count, loads[index].isFinite else { return 0 }
            return CGFloat(min(max(loads[index], 0), 100) / 100) * height
        }
    }

    /// The reeds as (P, E) groups; with `performanceCores` nil, everything is in the first group.
    public static func groups(count: Int, performanceCores: Int?) -> (performance: Range<Int>, efficiency: Range<Int>) {
        let p = min(max(performanceCores ?? count, 0), count)
        return (0..<p, p..<count)
    }

    public var body: some View {
        let count = maxBars ?? loads.count
        let heights = Self.heights(loads, count: count, height: style.height)
        let groups = Self.groups(count: count, performanceCores: performanceCores)
        HStack(alignment: .bottom, spacing: style.groupGap) {
            group(heights, groups.performance, tint: HUDColor.accent, caption: "P")
            if !groups.efficiency.isEmpty {
                group(heights, groups.efficiency, tint: HUDColor.muted, caption: "E")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU cores")
        .accessibilityValue(Self.spokenValue(loads))
    }

    @ViewBuilder
    private func group(_ heights: [CGFloat], _ range: Range<Int>, tint: Color, caption: String) -> some View {
        VStack(spacing: 2) {
            HStack(alignment: .bottom, spacing: style.gap) {
                ForEach(Array(range), id: \.self) { index in
                    ZStack(alignment: .bottom) {
                        Capsule().fill(HUDColor.divider(rendering.accessibility))
                        Capsule().fill(tint).frame(height: max(heights[index], 1))
                    }
                    .frame(width: style.barWidth, height: style.height)
                }
            }
            if style.showsCaptions, performanceCores != nil, !range.isEmpty {
                Text(caption).font(HUDFont.micro).foregroundStyle(HUDColor.textTertiary)
            }
        }
    }

    static func spokenValue(_ loads: [Double]) -> String {
        let finite = loads.filter(\.isFinite)
        guard !finite.isEmpty else { return "unknown" }
        return "\(finite.count) cores, average \(Int((finite.reduce(0, +) / Double(finite.count)).rounded())) percent"
    }
}
