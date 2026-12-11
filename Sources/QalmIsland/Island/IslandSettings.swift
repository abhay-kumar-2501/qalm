import Foundation
import QalmCore

/// `island.expandOn`: whether hovering opens the details along the bezel (the "Open details on
/// hover" setting, on by default). Hover never opens the drop-down card. Only an explicitly
/// stored value is a user's choice (the store keeps nothing for the default), so a stored
/// `click` stays click-only.
enum IslandExpandOn: String, Codable, Sendable, CaseIterable {
    case hover, click

    var title: String {
        switch self {
        case .hover: "Hover"
        case .click: "Click"
        }
    }
}

/// `island.display`: which displays get an Island (6.3).
enum IslandDisplayMode: String, Codable, Sendable, CaseIterable {
    /// The built-in display when it has a notch; otherwise the main display, as a pill.
    case notch
    /// The display with the key window.
    case main
    case all

    var title: String {
        switch self {
        case .notch: "Display with the notch"
        case .main: "Main display"
        case .all: "All displays"
        }
    }
}

extension IslandIdleGlyph {
    /// The name Settings shows; a pinned metric is named by `metricTitle` (its descriptor's title)
    /// or, without one, its ID.
    func title(metricTitle: String? = nil) -> String {
        switch self {
        case .battery: "Battery ring"
        case .coreBars: "Core bars"
        case .none: "None"
        case .metric(let id): metricTitle ?? id.rawValue
        }
    }
}

extension SettingKey where Value == Bool {
    /// `island.visible`, default on. Off hides the Island (no windows, listeners or sources)
    /// while the menu bar readout, which shares the feature switch, keeps running.
    static var islandVisible: SettingKey<Bool> { SettingKey("island.visible", default: true) }
    /// `island.readoutInIsland`, default on: the menu bar readout's status item hides and its
    /// values show in the Island (expanded line and idle right wing), so the right side of the
    /// notch has room. Only while the Island is shown; anyone who set it keeps their choice.
    static var islandReadoutInIsland: SettingKey<Bool> { SettingKey("island.readoutInIsland", default: true) }
    /// `island.quietInFocus`, default on: ranks 7 and 8 are suppressed while a Focus is on.
    static var islandQuietInFocus: SettingKey<Bool> { SettingKey("island.quietInFocus", default: true) }
    /// `island.pillWhenIdle`, default off: the no-notch pill stays on screen while idle.
    static var islandPillWhenIdle: SettingKey<Bool> { SettingKey("island.pillWhenIdle", default: false) }
    /// `island.hideWhileSharing`, default off: `sharingType = .none` on every Island window. Not a
    /// guarantee: on macOS 15 and later ScreenCaptureKit (used by most screen-sharing and recording
    /// apps) is reported not to honor it, so it stays opt-in and the copy promises nothing.
    static var islandHideWhileSharing: SettingKey<Bool> { SettingKey("island.hideWhileSharing", default: false) }

    /// `island.accessibilityAsked`, default off: the Island asked once to see app menus (shown the
    /// first time wings would show but the menus are unreadable). Set when the prompt shows, so
    /// "Not Now" is remembered and nothing asks again; Settings' toggle can.
    static var islandAccessibilityAsked: SettingKey<Bool> { SettingKey("island.accessibilityAsked", default: false) }

    /// `island.kind.<kind>`, default on: the per-kind switch of Settings > Island (6.4 rule 11).
    static func islandKindEnabled(_ kind: ActivityKind) -> SettingKey<Bool> {
        SettingKey("island.kind.\(kind.rawValue)", default: true)
    }
}

extension SettingKey where Value == IslandExpandOn {
    static var islandExpandOn: SettingKey<IslandExpandOn> { SettingKey("island.expandOn", default: .hover) }
}

extension SettingKey where Value == IslandDisplayMode {
    static var islandDisplay: SettingKey<IslandDisplayMode> { SettingKey("island.display", default: .notch) }
}

/// The activity kinds that get a switch in Settings, in the order shown. "Music and audio
/// playing" is the app playing sound (no track names, open point 4); notices always show (they are Core's route for one-time messages);
/// Focus is listed only when `system.focus` exists.
/// Accessibility for the Island: why, and where to allow it.
enum IslandAccessibility {
    static let why = "qalm uses Accessibility access to see where app menus end, so the Island can show more without covering them. Without it, the Island stays closed when it could cover a menu."
    /// The first-time prompt: a question, one sentence of why, and two buttons. "Allow Access…" ends
    /// in an ellipsis because macOS's own Accessibility prompt follows.
    static let promptTitle = "Allow Accessibility Access?"
    static let promptBody = "qalm uses it to see where app menus end, so the Island can show more without covering them."
    static let promptNotNow = "Not Now"
    static let promptAllow = "Allow Access…"
}

enum IslandKinds {
    static func switchable(focusAvailable: Bool) -> [ActivityKind] {
        var kinds: [ActivityKind] = [.power, .audio, .brightness, .privacy, .nowPlaying, .timer, .claude, .autopilot, .automation,
                                     .clipboard, .capture, .windowSnap, .bluetooth, .calendar, .keepAwake, .network]
        if focusAvailable { kinds.append(.focus) }
        return kinds
    }

    static func title(_ kind: ActivityKind) -> String {
        switch kind {
        case .power: "Power and charging"
        case .audio: "Volume, audio output, and microphone"
        case .brightness: "Brightness"
        case .privacy: "Microphone and camera"
        case .nowPlaying: "Music and other audio"
        case .timer: "Timers and stopwatch"
        case .claude: "Claude"
        case .autopilot: "Background tasks"
        case .automation: "Automations"
        case .clipboard: "Clipboard captures"
        case .capture: "Text from screen"
        case .windowSnap: "Window snaps"
        case .bluetooth: "Bluetooth"
        case .calendar: "Calendar"
        case .focus: "Focus"
        case .keepAwake: "Quick controls"
        case .network: "Network"
        case .notice: "Notices"
        }
    }

    /// Who serves a kind of activity. The one place that says it: the switch is exhaustive (no
    /// `default`), so a new `ActivityKind` does not compile until someone decides, and a test checks
    /// every `.sensorSource` kind's metrics against `IslandSensorNeeds` (the Island-only sensor profile).
    enum Provider: Equatable {
        /// One of the Island's own sources (`IslandSystemSources`), reading hub metrics.
        case sensorSource
        /// Posted by QalmTime (timers, calendar); no sensors.
        case qalmTime
        /// Posted by qalm's core (`Notices`); no sensors.
        case core
        /// Posted by another feature module (not in the Island-only app); no sensors of the Island's.
        case otherFeature(String)
    }

    static func provider(_ kind: ActivityKind) -> Provider {
        switch kind {
        case .power, .audio, .brightness, .privacy, .nowPlaying, .bluetooth, .focus: .sensorSource
        case .timer, .calendar: .qalmTime
        case .notice: .core
        case .claude: .otherFeature("QalmClaude")
        case .autopilot: .otherFeature("QalmAutopilot")
        case .automation: .otherFeature("QalmAutomations")
        case .clipboard: .otherFeature("QalmClipboard")
        case .windowSnap: .otherFeature("QalmWindows")
        case .capture: .otherFeature("QalmCapture")
        case .keepAwake: .otherFeature("QalmControl")
        case .network: .otherFeature("QalmTelemetry")
        }
    }

    /// Kinds that can never be switched off.
    static func isAlwaysOn(_ kind: ActivityKind) -> Bool { kind == .notice }
}

/// Which `island.rightGlyph` the Island acts on. A pinned metric this app may not show (the
/// Island-only app shows only the Island's own metrics) falls back to the setting's default glyph.
/// The stored value is never rewritten, so the full app, sharing the settings file, keeps the pin.
enum IslandPinning {
    /// - Parameter allowed: the metrics a pin may show; nil allows any.
    static func effective(_ stored: IslandIdleGlyph, allowed: Set<MetricID>?) -> IslandIdleGlyph {
        guard let metric = stored.metric, let allowed, !allowed.contains(metric) else { return stored }
        return SettingKey<IslandIdleGlyph>.islandRightGlyph.defaultValue
    }
}
