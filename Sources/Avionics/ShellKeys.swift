import AvionicsCore

/// Setting keys owned by the shell. Names follow the spec's `<feature>.<name>` convention.
extension SettingKey where Value == Bool {
    /// Set once the first-run onboarding has been finished or skipped.
    static var onboardingCompleted: SettingKey<Bool> { SettingKey<Bool>("app.onboardingCompleted", default: false) }
    /// `claude.copyFallback` (spec 5.2): off by default because it touches the pasteboard.
    static var claudeCopyFallback: SettingKey<Bool> { SettingKey<Bool>("claude.copyFallback", default: false) }
}

extension SettingKey where Value == String {
    /// `claude.model`: the default Claude model ID. Read by AvionicsClaude.
    static var claudeModel: SettingKey<String> { SettingKey<String>("claude.model", default: "claude-opus-5-5") }
}

extension FeatureID {
    var displayName: String {
        switch self {
        case .launcher: "Command Bar"
        case .claude: "Claude"
        case .windows: "Windows"
        case .clipboard: "Clipboard History"
        }
    }

    var symbolName: String {
        switch self {
        case .launcher: "magnifyingglass"
        case .claude: "sparkles"
        case .windows: "rectangle.split.2x1"
        case .clipboard: "doc.on.clipboard"
        }
    }
}
