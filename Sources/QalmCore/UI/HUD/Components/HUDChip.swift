import SwiftUI

/// A status light (BRAND.md 10.8): state as ripples, so it never depends on colour. A hollow ring
/// is off; a drop is normal or advisory; a drop with one ring is caution; a drop with two rings is
/// warning. Static (a light never blinks); a newly lit light sends ripples with `hudRipple`.
/// Decorative: the state word beside it carries the meaning for VoiceOver.
public struct HUDStatusLight: View {
    public var rings: Int
    public var tint: HUDTint
    public var lit: Bool
    public var size: CGFloat

    public init(rings: Int = 0, tint: HUDTint = .accent, lit: Bool = true, size: CGFloat = 14) {
        self.rings = min(max(rings, 0), 2)
        self.tint = tint
        self.lit = lit
        self.size = size
    }

    /// The light for a metric state: moss drop, honey drop and ring, clay drop and two rings.
    public init(state: MetricState, size: CGFloat = 14) {
        switch state {
        case .normal: self.init(rings: 0, tint: .normal, size: size)
        case .caution: self.init(rings: 1, tint: .caution, size: size)
        case .warning: self.init(rings: 2, tint: .warning, size: size)
        }
    }

    public var body: some View {
        let color = tint.color
        Canvas { context, canvas in
            let c = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
            let u = min(canvas.width, canvas.height) / 14
            func circle(_ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: c.x - r * u, y: c.y - r * u, width: r * 2 * u, height: r * 2 * u))
            }
            if !lit {
                context.stroke(circle(3), with: .color(HUDColor.lineStrong), lineWidth: 1.25 * u)
                return
            }
            context.fill(circle(2.5), with: .color(color))
            if rings >= 1 { context.stroke(circle(4.75), with: .color(color), lineWidth: 1.25 * u) }
            if rings >= 2 { context.stroke(circle(6.75), with: .color(color.opacity(0.55)), lineWidth: 1 * u) }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A small capsule for states and tags: `CHARGING`, `ESTIMATED`, `UNDOCUMENTED`. The string is kept
/// as written and drawn lowercase. A state chip carries its status light; the ▲ ✕ glyph is added
/// when Differentiate Without Colour is on.
public struct HUDChip: View {
    public var text: String
    public var tint: HUDTint
    public var glyph: String?
    public var state: MetricState?
    @Environment(\.hudRendering) private var rendering

    public init(_ text: String, tint: HUDTint = .primary, glyph: String? = nil) {
        self.text = text
        self.tint = tint
        self.glyph = glyph
    }

    /// A chip for a metric state: tinted, with its status light.
    public init(_ text: String, state: MetricState) {
        self.init(text, tint: state.tint, glyph: state.glyph)
        self.state = state
    }

    /// What VoiceOver reads: the original string; the glyph and the light are hidden.
    public var spokenText: String { text }

    public var body: some View {
        let a11y = rendering.accessibility
        let tinted = tint != .primary
        let shape = Capsule()
        HStack(spacing: 4) {
            if let state { HUDStatusLight(state: state, size: 12) }
            if let glyph, rendering.forcesStateGlyphs {
                Text(glyph).accessibilityHidden(true)
            }
            Text(text)
                .textCase(HUDFont.labelCase)
        }
        .font(HUDFont.label)
        .tracking(HUDFont.labelTracking)
        .foregroundStyle(tinted ? tint.color : HUDColor.secondaryText(a11y))
        .padding(.leading, state == nil ? 8 : 4)
        .padding(.trailing, 8)
        .padding(.vertical, 2)
        .background(tinted ? tint.color.opacity(0.12) : Color.clear, in: shape)
        .overlay(shape.strokeBorder(tinted && !a11y.increaseContrast ? Color.clear : HUDColor.line(a11y),
                                    lineWidth: HUDMetrics.hairline))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenText)
    }
}

/// A rounded key: `raised` with a 1 pt `lineStrong` edge and a 2 pt bottom edge, keycap font.
/// `HUDKeycap("⌃")`, `HUDKeycap("Space")`. Key names are never case-transformed.
public struct HUDKeycap: View {
    public var label: String
    /// A 16 pt key for status lines; the regular key is 20 pt.
    public var compact: Bool
    @Environment(\.hudRendering) private var rendering

    public init(_ label: String, compact: Bool = false) {
        self.label = label
        self.compact = compact
    }

    public var body: some View {
        let a11y = rendering.accessibility
        let shape = RoundedRectangle(cornerRadius: HUDMetrics.radiusKeycap, style: .continuous)
        Text(label)
            .font(HUDFont.keycap)
            .foregroundStyle(HUDColor.textPrimary)
            .padding(.horizontal, compact ? 4 : 6)
            .frame(minWidth: compact ? 16 : 20, minHeight: compact ? 16 : 20)
            .padding(.bottom, 2)
            .background(HUDColor.raised, in: shape)
            .overlay(shape.strokeBorder(HUDColor.line(a11y), lineWidth: HUDMetrics.hairline))
            .overlay(alignment: .bottom) {
                // The 2 pt bottom edge: the key's thickness.
                Capsule()
                    .fill(HUDColor.line(a11y))
                    .frame(height: 2)
                    .padding(.horizontal, HUDMetrics.radiusKeycap)
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(HUDKeycap.spoken(label))
    }

    /// Spoken form of the common modifier glyphs.
    public static func spoken(_ label: String) -> String {
        switch label {
        case "⌃": "Control"
        case "⌥": "Option"
        case "⌘": "Command"
        case "⇧": "Shift"
        case "⎋": "Escape"
        case "↩", "⏎": "Return"
        case "⇥": "Tab"
        case "⌫": "Delete"
        case "←": "Left arrow"
        case "→": "Right arrow"
        case "↑": "Up arrow"
        case "↓": "Down arrow"
        default: label
        }
    }
}
