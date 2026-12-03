import Foundation

/// The single home for new and changed UI strings (UI-PRD 7.2). Each is a static function
/// returning `String(localized:)` with a stable key and a comment, so a later string catalogue
/// is mechanical. English only in this release. Voice: sentence case, acronyms as written.
public enum QStrings {
    // MARK: Appearance

    public static func appearanceTitle() -> String {
        String(localized: "appearance.title", defaultValue: "Appearance", comment: "Settings group title for theme and mode")
    }

    public static func themeLabel() -> String {
        String(localized: "appearance.theme.label", defaultValue: "Theme", comment: "Label of the theme picker")
    }

    public static func modeLabel() -> String {
        String(localized: "appearance.mode.label", defaultValue: "Mode", comment: "Label of the light/dark mode picker")
    }

    /// The display name of a built-in theme; unknown ids show the theme's own name.
    public static func themeName(_ id: String) -> String {
        switch id {
        case "ion": String(localized: "appearance.theme.ion", defaultValue: "Ion", comment: "Theme name: graphite with violet")
        case "sage": String(localized: "appearance.theme.sage", defaultValue: "Sage", comment: "Theme name: green graphite with teal")
        case "system": String(localized: "appearance.theme.system", defaultValue: "System", comment: "Theme name: neutral greys with the macOS accent")
        default: ThemeRegistry.builtIn.first { $0.id == id }?.name ?? id
        }
    }

    public static func modeName(_ mode: AppearanceMode) -> String {
        switch mode {
        case .system: String(localized: "appearance.mode.system", defaultValue: "Match system", comment: "Appearance mode that follows macOS")
        case .dark: String(localized: "appearance.mode.dark", defaultValue: "Dark", comment: "Dark appearance mode")
        case .light: String(localized: "appearance.mode.light", defaultValue: "Light", comment: "Light appearance mode")
        }
    }

    // MARK: State words (paired with a shape glyph, UI-PRD 4.19)

    public static func stateWord(_ state: MetricState) -> String {
        switch state {
        case .normal: String(localized: "state.normal", defaultValue: "Normal", comment: "Metric state word")
        case .caution: String(localized: "state.caution", defaultValue: "Caution", comment: "Metric state word")
        case .warning: String(localized: "state.warning", defaultValue: "Warning", comment: "Metric state word")
        }
    }
}
