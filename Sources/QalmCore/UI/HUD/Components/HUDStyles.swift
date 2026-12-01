import SwiftUI

// Controls (spec 5.6). Focus is a 1 pt accent border plus the corner brackets, never a glow alone.

/// Focus treatment shared by the controls: a 1 pt accent border and corner brackets just outside it.
private struct HUDFocusMark: View {
    let radius: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(HUDColor.accent, lineWidth: HUDMetrics.hairline)
            HUDCornerBrackets(focused: true, inset: -4)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Button style: `.primary` is a accent-outlined filled key, `.secondary` a quiet bordered one.
/// Label text is uppercase in the label font.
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
            let shape = RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
            let primary = kind == .primary
            configuration.label
                .font(HUDFont.label)
                .tracking(HUDFont.labelTracking)
                .textCase(.uppercase)
                .foregroundStyle(primary ? HUDColor.accent : HUDColor.textPrimary)
                .padding(.horizontal, 12)
                .frame(minHeight: 24)
                .background(primary ? HUDColor.accent.opacity(configuration.isPressed ? 0.28 : 0.14)
                                    : (configuration.isPressed ? HUDColor.raised : HUDColor.inset), in: shape)
                .overlay(shape.strokeBorder(primary ? HUDColor.accent : HUDColor.line(a11y), lineWidth: HUDMetrics.hairline))
                .overlay { if isFocused { HUDFocusMark(radius: HUDMetrics.radiusCard) } }
                .opacity(isEnabled ? 1 : 0.4)
                .animation(HUDMotion.resolved(.snap, for: a11y), value: configuration.isPressed)
        }
    }
}

/// Toggle style: a 28 x 12 pt track with a sliding block, and the words ON / OFF so state never
/// rests on colour alone. Label on the left.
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
                    Text(on ? "ON" : "OFF")
                        .font(HUDFont.micro)
                        .foregroundStyle(on ? HUDColor.accent : HUDColor.secondaryText(a11y))
                    track(on: on, a11y: a11y)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay { if isFocused { HUDFocusMark(radius: HUDMetrics.radiusChip) } }
            .opacity(isEnabled ? 1 : 0.4)
            .accessibilityValue(on ? "on" : "off")
        }

        private func track(on: Bool, a11y: HUDAccessibility) -> some View {
            let shape = RoundedRectangle(cornerRadius: HUDMetrics.radiusChip, style: .continuous)
            return shape
                .fill(on ? HUDColor.accent.opacity(0.18) : HUDColor.inset)
                .overlay(shape.strokeBorder(on ? HUDColor.accent : HUDColor.line(a11y), lineWidth: HUDMetrics.hairline))
                .overlay(alignment: on ? .trailing : .leading) {
                    Rectangle()
                        .fill(on ? HUDColor.accent : HUDColor.textTertiary)
                        .frame(width: 8, height: 8)
                        .padding(2)
                }
                .frame(width: 28, height: 12)
                .animation(HUDMotion.resolved(.snap, for: a11y), value: on)
        }
    }
}

/// Text field style: an `inset` well with a 1 pt border. The system draws the focus ring; add
/// `.hudFocusBorder(isFocused)` with a `@FocusState` for the accent border and corner brackets.
public struct HUDTextFieldStyle: @preconcurrency TextFieldStyle {
    public init() {}

    @MainActor public func _body(configuration: TextField<Self._Label>) -> some View {
        StyledField(field: configuration)
    }

    private struct StyledField: View {
        let field: TextField<HUDTextFieldStyle._Label>
        @Environment(\.hudRendering) private var rendering

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
            field
                .textFieldStyle(.plain)
                .font(HUDFont.body)
                .foregroundStyle(HUDColor.textPrimary)
                .padding(.horizontal, 8)
                .frame(minHeight: 24)
                .background(HUDColor.inset, in: shape)
                .overlay(shape.strokeBorder(HUDColor.line(rendering.accessibility), lineWidth: HUDMetrics.hairline))
        }
    }
}

/// Row treatment for lists: padding, and on selection the `raised` background plus corner brackets.
public struct HUDListRowStyle: ViewModifier {
    public var selected: Bool
    @Environment(\.hudRendering) private var rendering

    public init(selected: Bool) { self.selected = selected }

    public func body(content: Content) -> some View {
        let a11y = rendering.accessibility
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? HUDColor.raised : Color.clear)
            .overlay { if selected { HUDCornerBrackets(focused: true, inset: 2) } }
            .animation(HUDMotion.resolved(.snap, for: a11y), value: selected)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

public extension View {
    /// A list row in HUD style; `selected` raises it and adds the corner brackets.
    func hudListRow(selected: Bool) -> some View { modifier(HUDListRowStyle(selected: selected)) }

    /// A 1 pt accent border and the corner brackets while `focused`, for controls that track focus themselves.
    func hudFocusBorder(_ focused: Bool, radius: CGFloat = HUDMetrics.radiusCard) -> some View {
        overlay { if focused { HUDFocusMark(radius: radius) } }
    }
}

public extension ButtonStyle where Self == HUDButtonStyle {
    static var hudPrimary: HUDButtonStyle { HUDButtonStyle(.primary) }
    static var hudSecondary: HUDButtonStyle { HUDButtonStyle(.secondary) }
}

public extension ToggleStyle where Self == HUDToggleStyle {
    static var hud: HUDToggleStyle { HUDToggleStyle() }
}

public extension TextFieldStyle where Self == HUDTextFieldStyle {
    static var hud: HUDTextFieldStyle { HUDTextFieldStyle() }
}
