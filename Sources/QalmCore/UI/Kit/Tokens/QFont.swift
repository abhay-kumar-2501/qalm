import AppKit
import SwiftUI

/// Lumen type tokens (UI-PRD 3.3). System fonts only, default design (not Rounded); SF Pro
/// Expanded for units and labels, SF Mono for dense data and code.
///
/// `Text("82").qFont(.numeralL)` applies the font, its tracking and tabular digits from
/// `\.qTheme`. `theme.font(.body)` gives the bare `Font`.
public enum QFont {
    public enum Token: String, CaseIterable, Sendable {
        case display, numeralXL, numeralL, numeralM, field, title, rowTitle, body, headline
        case value, data, code, label, caption, keycap, micro, menuBar
    }

    /// The SwiftUI font for a type row (tracking is applied by `qFont`, not here).
    public static func font(_ spec: QalmTheme.TypeSpec) -> Font {
        let size = CGFloat(spec.size)
        let weight = swiftUIWeight(spec.weight)
        var font: Font
        switch spec.family {
        case .pro: font = .system(size: size, weight: weight, design: .default)
        case .proExpanded: font = .system(size: size, weight: weight, design: .default).width(.expanded)
        case .mono: font = .system(size: size, weight: weight, design: .monospaced)
        }
        if spec.tabular { font = font.monospacedDigit() }
        return font
    }

    /// The AppKit font for a type row (menu bar readout, AppKit labels).
    public static func nsFont(_ spec: QalmTheme.TypeSpec) -> NSFont {
        let size = CGFloat(spec.size)
        let weight = appKitWeight(spec.weight)
        switch spec.family {
        case .mono:
            return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        case .proExpanded:
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            let descriptor = base.fontDescriptor.addingAttributes([
                .traits: [NSFontDescriptor.TraitKey.width: NSFont.Width.expanded.rawValue,
                          NSFontDescriptor.TraitKey.weight: weight.rawValue],
            ])
            return NSFont(descriptor: descriptor, size: size) ?? base
        case .pro:
            return spec.tabular ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                                : NSFont.systemFont(ofSize: size, weight: weight)
        }
    }

    /// The default-theme font for a token, for code that has no environment (legacy bridge).
    public static func standard(_ token: Token) -> Font { font(QalmTheme.TypeTable.standard.spec(token)) }

    static func swiftUIWeight(_ w: QalmTheme.TypeSpec.Weight) -> Font.Weight {
        switch w {
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        }
    }

    static func appKitWeight(_ w: QalmTheme.TypeSpec.Weight) -> NSFont.Weight {
        switch w {
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        }
    }
}

public extension View {
    /// Font, tracking and tabular digits of a Lumen type token, from `\.qTheme`.
    func qFont(_ token: QFont.Token) -> some View { modifier(QFontModifier(token: token)) }
}

private struct QFontModifier: ViewModifier {
    let token: QFont.Token
    @Environment(\.qTheme) private var theme

    func body(content: Content) -> some View {
        content.font(theme.font(token)).tracking(theme.tracking(token))
    }
}
