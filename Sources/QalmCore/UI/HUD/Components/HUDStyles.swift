import SwiftUI

// HUD controls, kept for the Island only: every other surface uses the system button and toggle
// styles. (spec 5.5, 5.6). Focus is a 2 pt accent ring offset 2 pt from the control and following
// its corner radius plus 2 (3 pt under Increase Contrast). No brackets, no glow.

public extension HUDColor {
    /// Text and knobs on an `accent` fill: white on pond (light), deep pond on pond (dark).
    static var onAccent: Color {
        dynamic(light: HUDTheme.activeBox.theme.palette.raised, dark: HUDTheme.activeBox.theme.darkPalette.canvas)
    }
}

/// The focus ring shared by the controls.
private struct HUDFocusMark: View {
    let radius: CGFloat
    @Environment(\.hudRendering) private var rendering
    var body: some View {
        let width = HUDMetrics.focusRing(rendering.accessibility)
        let gap: CGFloat = 2
        RoundedRectangle(cornerRadius: radius + gap, style: .continuous)
            .strokeBorder(HUDColor.accent, lineWidth: width)
            .padding(-(gap + width))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Button style: `.primary` is a filled `accent` button, `.secondary` a quiet `inset` one with a
/// hairline edge. Text keeps its sentence case in the label font.
public struct HUDButtonStyle: ButtonStyle {
    public enum Kind: Sendable, Equatable { case primary, secondary }
    public var kind: Kind

    public init(_ kind: Kind = .secondary) { self.kind = kind }

    public func makeBody(configuration: Configuration) -> some View {
        StyledButton(kind: kind, configuration: configuration)
    }

    private struct StyledButton: View {
        let kind: Kind
        let configuration: ButtonStyleConfiguration
        @Environment(\.hudRendering) private var rendering
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let a11y = rendering.accessibility
            let shape = RoundedRectangle(cornerRadius: HUDMetrics.radiusControl, style: .continuous)
            let primary = kind == .primary
            configuration.label
                .font(HUDFont.label)
                .tracking(HUDFont.labelTracking)
                .foregroundStyle(primary ? HUDColor.onAccent : HUDColor.textPrimary)
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
                .background(primary ? HUDColor.accent.opacity(configuration.isPressed ? 0.85 : 1)
                                    : (configuration.isPressed ? HUDColor.raised : HUDColor.inset), in: shape)
                .overlay(shape.strokeBorder(primary ? Color.clear : HUDColor.line(a11y), lineWidth: HUDMetrics.hairline))
                .overlay { if isFocused { HUDFocusMark(radius: HUDMetrics.radiusControl) } }
                .opacity(isEnabled ? 1 : 0.4)
                .animation(HUDMotion.resolved(.snap, for: a11y), value: configuration.isPressed)
        }
    }
}

/// Toggle style: a 30 x 18 pt capsule track with a sliding knob, and the words on / off (drawn
/// lowercase) so state never rests on colour alone. Label on the left.
public struct HUDToggleStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        StyledToggle(configuration: configuration)
    }

    private struct StyledToggle: View {
        let configuration: ToggleStyleConfiguration
        @Environment(\.hudRendering) private var rendering
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let a11y = rendering.accessibility
            let on = configuration.isOn
            Button { configuration.isOn.toggle() } label: {
                HStack(spacing: 8) {
                    configuration.label
                        .font(HUDFont.body)
                        .foregroundStyle(HUDColor.textPrimary)
                    Spacer(minLength: 8)
                    Text("ON/OFF")
                        .hidden()
                        .overlay(alignment: .trailing) {
                            Text(on ? "ON" : "OFF")
                                .textCase(HUDFont.labelCase)
                                .foregroundStyle(on ? HUDColor.accent : HUDColor.secondaryText(a11y))
                        }
                        .font(HUDFont.micro)
                        .tracking(HUDFont.microTracking)
                    track(on: on, a11y: a11y)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay { if isFocused { HUDFocusMark(radius: 9) } }
            .opacity(isEnabled ? 1 : 0.4)
            .accessibilityValue(on ? "on" : "off")
        }

        private func track(on: Bool, a11y: HUDAccessibility) -> some View {
            Capsule()
                .fill(on ? HUDColor.accent : HUDColor.inset)
                .overlay(Capsule().strokeBorder(on ? Color.clear : HUDColor.line(a11y), lineWidth: HUDMetrics.hairline))
                .overlay(alignment: on ? .trailing : .leading) {
                    Circle()
                        .fill(on ? HUDColor.onAccent : HUDColor.textTertiary)
                        .frame(width: 12, height: 12)
                        .padding(3)
                }
                .frame(width: 30, height: 18)
                .animation(HUDMotion.resolved(.snap, for: a11y), value: on)
        }
    }
}

public extension ButtonStyle where Self == HUDButtonStyle {
    static var hudPrimary: HUDButtonStyle { HUDButtonStyle(.primary) }
    static var hudSecondary: HUDButtonStyle { HUDButtonStyle(.secondary) }
}

public extension ToggleStyle where Self == HUDToggleStyle {
    static var hud: HUDToggleStyle { HUDToggleStyle() }
}
