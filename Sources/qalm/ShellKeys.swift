import QalmCore

/// Setting keys owned by the shell. Names follow the spec's `<feature>.<name>` convention.
extension SettingKey where Value == Bool {
    /// Set once the first-run onboarding has been finished or skipped.
    static var onboardingCompleted: SettingKey<Bool> { SettingKey<Bool>("app.onboardingCompleted", default: false) }
    /// `shell.v2NoticeShown` (v2 spec 2.8 step 5): the "what changed" notice for users coming from
    /// v1 has been shown. Set when it opens, so it appears once.
    static var v2NoticeShown: SettingKey<Bool> { SettingKey<Bool>("shell.v2NoticeShown", default: false) }
}

extension FeatureID {
    var displayName: String {
        switch self {
        case .launcher: "Command Bar"
        case .claude: "Claude"
        case .windows: "Windows"
        case .clipboard: "Clipboard History"
        case .island: "Island & Menu Bar"
        case .telemetry: "Mac Stats"
        case .scale: "Trackpad Scale"
        case .capture: "Snippets & Screen Text"
        case .control: "System Commands"
        case .time: "Timers"
        case .autopilot: "Background tasks"
        case .automations: "Automations"
        case .sensors: "Sensors"
        }
    }

    var symbolName: String {
        switch self {
        case .launcher: "magnifyingglass"
        case .claude: "sparkles"
        case .windows: "rectangle.split.2x1"
        case .clipboard: "doc.on.clipboard"
        case .island: "capsule.tophalf.filled"
        case .telemetry: "gauge.with.dots.needle.67percent"
        case .scale: "scalemass"
        case .capture: "text.viewfinder"
        case .control: "slider.horizontal.3"
        case .time: "timer"
        case .autopilot: "airplane"
        case .automations: "arrow.triangle.branch"
        case .sensors: "sensor"
        }
    }
}
