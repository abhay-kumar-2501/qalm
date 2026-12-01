import SwiftUI

/// The four L-shaped bracket strokes (10 pt arms) inset from the rect's corners.
/// With `focused`, also a 4 pt tick at the centre of each edge.
public struct HUDCornerBracketShape: Shape {
    public var focused: Bool
    public var inset: CGFloat
    public var arm: CGFloat

    public static let centreTick: CGFloat = 4

    public init(focused: Bool = false, inset: CGFloat = HUDMetrics.bracketInset, arm: CGFloat = HUDMetrics.bracket) {
        self.focused = focused
        self.inset = inset
        self.arm = arm
    }

    public func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        guard r.width > 0, r.height > 0 else { return Path() }
        let a = min(arm, r.width / 2, r.height / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY + a))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + a, y: r.minY))
        p.move(to: CGPoint(x: r.maxX - a, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY + a))
        p.move(to: CGPoint(x: r.maxX, y: r.maxY - a))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - a, y: r.maxY))
        p.move(to: CGPoint(x: r.minX + a, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - a))
        if focused {
            let t = Self.centreTick
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.midX, y: r.minY + t))
            p.move(to: CGPoint(x: r.midX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY - t))
            p.move(to: CGPoint(x: r.minX, y: r.midY))
            p.addLine(to: CGPoint(x: r.minX + t, y: r.midY))
            p.move(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.maxX - t, y: r.midY))
        }
        return p
    }
}

/// Corner brackets: not drawn in the qalm look (theme `bracket` is 0); kept so call sites compile.
/// Draws only if a theme sets a bracket length.
public struct HUDCornerBrackets: View {
    public var focused: Bool
    public var inset: CGFloat
    @Environment(\.hudRendering) private var rendering

    public init(focused: Bool = false, inset: CGFloat = HUDMetrics.bracketInset) {
        self.focused = focused
        self.inset = inset
    }

    @ViewBuilder public var body: some View {
        if HUDMetrics.bracket > 0 {
            HUDCornerBracketShape(focused: focused, inset: inset)
                .stroke(focused ? HUDColor.accent : HUDColor.line(rendering.accessibility),
                        style: StrokeStyle(lineWidth: HUDMetrics.hairline, lineCap: .square, lineJoin: .miter))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
