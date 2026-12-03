import SwiftUI

/// Elevation and depth (UI-PRD 3.6). Plates get depth from density and a lit top edge, not
/// from drop shadows; only popovers and toasts over content cast `e2`.
public enum QElevation {
    /// A shadow as plain values.
    public struct Shadow: Sendable, Equatable {
        public var color: UInt32
        public var opacity: Double
        public var radius: CGFloat
        public var y: CGFloat
    }

    /// `e2`: popovers and toasts over content. y 8, blur 28, black 22% (light) / 45% (dark).
    public static func e2(_ scheme: QScheme) -> Shadow {
        Shadow(color: 0x000000, opacity: scheme == .dark ? 0.45 : 0.22, radius: 28, y: 8)
    }

    /// The plate edge's light-appearance shadow: y 1, blur 3, black 6%. None in dark.
    public static func plateShadow(_ scheme: QScheme) -> Shadow? {
        scheme == .light ? Shadow(color: 0x000000, opacity: 0.06, radius: 3, y: 1) : nil
    }

    /// The plate edge highlight: white 12% (dark) or 80% (light) at the top, fading to 0 by 40%
    /// of the height.
    public static func plateEdgeOpacity(_ scheme: QScheme) -> Double { scheme == .dark ? 0.12 : 0.80 }
    public static let plateEdgeFadeStop: Double = 0.4

    /// The live-light glow: `accent` at 50%, radius 6, no offset. Nil in light appearance and
    /// under Reduce Transparency or Increase Contrast (UI-PRD 3.2.1, 3.7.3).
    public static func glow(_ theme: ResolvedTheme) -> Shadow? {
        guard theme.rendering.showsGlow(theme.scheme) else { return nil }
        return Shadow(color: theme.hex(.accent), opacity: 0.5, radius: 6, y: 0)
    }
}

public extension View {
    /// Applies a Lumen shadow (nil draws none).
    func qShadow(_ shadow: QElevation.Shadow?) -> some View {
        self.shadow(color: shadow.map { Color.q($0.color, $0.opacity) } ?? .clear,
                    radius: shadow?.radius ?? 0, x: 0, y: shadow?.y ?? 0)
    }

    /// The 1 pt lit top edge of a plate (`plateEdge`), following the plate's shape.
    func qPlateEdge(cornerRadius: CGFloat = QRadius.plate) -> some View {
        modifier(QPlateEdgeModifier(cornerRadius: cornerRadius))
    }
}

private struct QPlateEdgeModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.qTheme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .overlay {
                if theme.rendering.drawsLineEdges {
                    shape.strokeBorder(theme.color(.line), lineWidth: QStroke.hairline)
                } else {
                    shape.strokeBorder(
                        LinearGradient(stops: [
                            .init(color: .white.opacity(QElevation.plateEdgeOpacity(theme.scheme)), location: 0),
                            .init(color: .white.opacity(0), location: QElevation.plateEdgeFadeStop),
                        ], startPoint: .top, endPoint: .bottom),
                        lineWidth: QStroke.hairline)
                }
            }
            .qShadow(QElevation.plateShadow(theme.scheme))
    }
}
