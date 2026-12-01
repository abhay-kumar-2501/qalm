import SwiftUI

/// A small bordered capsule for states and tags: `CHARGING`, `ESTIMATED`, `UNDOCUMENTED`.
/// Text is uppercased. `glyph` (▲ ✕) is shown before the text; use `init(state:)` to get the
/// state glyph and tint automatically.
public struct HUDChip: View {
    public var text: String
    public var tint: HUDTint
    public var glyph: String?
    @Environment(\.hudRendering) private var rendering

    public init(_ text: String, tint: HUDTint = .primary, glyph: String? = nil) {
        self.text = text
        self.tint = tint
        self.glyph = glyph
    }

    /// A chip for a metric state: tinted, with ▲ or ✕ for caution and warning.
    public init(_ text: String, state: MetricState) {
        self.init(text, tint: state.tint, glyph: state.glyph)
    }

    /// What VoiceOver reads: the glyph is spoken as the text it stands for, not as a symbol.
    public var spokenText: String { HUDFormat.label(text) }

    public var body: some View {
        let a11y = rendering.accessibility
        let borderColor = tint == .primary ? HUDColor.line(a11y) : tint.color
        HStack(spacing: 4) {
            if let glyph {
                Text(glyph).accessibilityHidden(true)
            }
            Text(HUDFormat.label(text))
        }
        .font(HUDFont.label)
        .tracking(HUDFont.labelTracking)
        .foregroundStyle(tint == .primary ? HUDColor.secondaryText(a11y) : tint.color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .overlay(
            RoundedRectangle(cornerRadius: HUDMetrics.radiusChip, style: .continuous)
                .strokeBorder(borderColor, lineWidth: HUDMetrics.hairline)
        )
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenText)
    }
}

/// A rounded key: 1 pt border, a 2 pt bottom edge, keycap font. `HUDKeycap("⌃")`, `HUDKeycap("Space")`.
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
                Rectangle()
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
