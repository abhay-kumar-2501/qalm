import QalmCore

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
        case .time: "Plan & Time"
        case .autopilot: "Background Tasks"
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
