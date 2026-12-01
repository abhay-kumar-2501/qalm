import SwiftUI

// Static decoration and appear/glow helpers (spec 5.5, 5.7). Nothing here repeats or loops.

public extension View {
    /// Glow (spec 5.5): `shadow(tint at 0.45, radius 6)`, only when `active` and the rendering allows it
    /// (never under Increase Contrast). Never put it on text.
    func hudGlow(_ tint: HUDTint, active: Bool = true) -> some View {
        modifier(HUDGlowModifier(tint: tint, active: active))
    }
}

private struct HUDGlowModifier: ViewModifier {
    let tint: HUDTint
    let active: Bool
    @Environment(\.hudRendering) private var rendering

    func body(content: Content) -> some View {
        let on = rendering.showsGlow && active
        content.shadow(color: tint.color.opacity(on ? HUDMetrics.glowOpacity : 0),
                       radius: on ? HUDMetrics.glowRadius : 0)
    }
}

/// Tick ruler along a section divider: a 3 pt tick every 8 pt, a 6 pt tick every 40 pt, `textTertiary`.
/// Static; decorative, hidden from VoiceOver. Height is 6 pt, width fills the proposal.
public struct HUDTickRuler: View {
    public static let minorLength: CGFloat = 3
    public static let majorLength: CGFloat = 6
    public static let minorSpacing: CGFloat = 8
    public static let majorSpacing: CGFloat = 40

    public init() {}

    /// Tick positions along the ruler for a given width: x and whether it is a long tick.
    public static func ticks(width: CGFloat) -> [(x: CGFloat, major: Bool)] {
        guard width > 0 else { return [] }
        let perMajor = Int(majorSpacing / minorSpacing)
        var result: [(x: CGFloat, major: Bool)] = []
        var index = 0
        while CGFloat(index) * minorSpacing <= width {
            result.append((CGFloat(index) * minorSpacing, index % perMajor == 0))
            index += 1
        }
        return result
    }

    public var body: some View {
        Canvas { context, size in
            var path = Path()
            for tick in Self.ticks(width: size.width) {
                path.move(to: CGPoint(x: tick.x, y: 0))
                path.addLine(to: CGPoint(x: tick.x, y: tick.major ? Self.majorLength : Self.minorLength))
            }
            context.stroke(path, with: .color(HUDColor.textTertiary), lineWidth: HUDMetrics.hairline)
        }
        .frame(height: Self.majorLength)
        .accessibilityHidden(true)
    }
}

/// The appear transition (spec 5.7): rows fade up 4 pt, staggered by `HUDMotion.bootDelay`.
/// Under Reduce Motion: a plain fade, no offset, no delay. Runs once on first appear.
public struct HUDBootSequence: ViewModifier {
    public static let rise: CGFloat = 4

    public let row: Int
    @Environment(\.hudRendering) private var rendering
    @State private var appeared = false

    public init(row: Int) { self.row = row }

    public func body(content: Content) -> some View {
        let a11y = rendering.accessibility
        content
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared || a11y.reduceMotion ? 0 : Self.rise)
            .onAppear {
                guard !appeared else { return }
                let animation = HUDMotion.resolved(.snap, for: a11y)
                    .delay(HUDMotion.bootDelay(row: row, for: a11y))
                withAnimation(animation) { appeared = true }
            }
    }
}

public extension View {
    /// Fades this row up on first appearance; `row` sets the stagger.
    func hudBoot(row: Int) -> some View { modifier(HUDBootSequence(row: row)) }
}
