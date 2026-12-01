import Foundation
import QalmCore

/// `island.expandOn`: what opens the tray.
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
        case .notch: "Notch"
        case .main: "Main display"
        case .all: "All displays"
        }
    }
}

/// `island.leftGlyph` / `island.rightGlyph`: the idle glyph in a wing.
enum IslandIdleGlyph: String, Codable, Sendable, CaseIterable {
    case battery, coreBars, none

    var title: String {
        switch self {
        case .battery: "Battery ring"
        case .coreBars: "Core bars"
        case .none: "None"
        }
    }
}

extension SettingKey where Value == Bool {
    /// `island.visible`, default on. Off hides the Island (no windows, listeners or sources)
    /// while the menu bar readout, which shares the feature switch, keeps running.
    static var islandVisible: SettingKey<Bool> { SettingKey("island.visible", default: true) }
    /// `island.quietInFocus`, default on: ranks 7 and 8 are suppressed while a Focus is on.
    static var islandQuietInFocus: SettingKey<Bool> { SettingKey("island.quietInFocus", default: true) }
    /// `island.pillWhenIdle`, default off: the no-notch pill stays on screen while idle.
    static var islandPillWhenIdle: SettingKey<Bool> { SettingKey("island.pillWhenIdle", default: false) }
    /// `island.hideWhileSharing`, default off: `sharingType = .none` on every Island window.
    static var islandHideWhileSharing: SettingKey<Bool> { SettingKey("island.hideWhileSharing", default: false) }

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

extension SettingKey where Value == IslandIdleGlyph {
    static var islandLeftGlyph: SettingKey<IslandIdleGlyph> { SettingKey("island.leftGlyph", default: .battery) }
    static var islandRightGlyph: SettingKey<IslandIdleGlyph> { SettingKey("island.rightGlyph", default: .coreBars) }
}

/// The activity kinds that get a switch in Settings, in the order shown. Now Playing (open
/// point 4) and brightness (open point 3) are cut from v2.0; notices always show (they are
/// Core's route for one-time messages); Focus is listed only when `system.focus` exists.
enum IslandKinds {
    static func switchable(focusAvailable: Bool) -> [ActivityKind] {
        var kinds: [ActivityKind] = [.power, .audio, .privacy, .timer, .claude, .autopilot, .automation,
                                     .clipboard, .capture, .windowSnap, .bluetooth, .calendar, .keepAwake, .network]
        if focusAvailable { kinds.append(.focus) }
        return kinds
    }

    static func title(_ kind: ActivityKind) -> String {
        switch kind {
        case .power: "Power and charging"
        case .audio: "Volume and output"
        case .brightness: "Brightness"
        case .privacy: "Microphone and camera"
        case .nowPlaying: "Now Playing"
        case .timer: "Timers and stopwatch"
        case .claude: "Claude"
        case .autopilot: "Autopilot"
        case .automation: "Automations"
        case .clipboard: "Clipboard captures"
        case .capture: "Text from screen"
        case .windowSnap: "Window snaps"
        case .bluetooth: "Bluetooth"
        case .calendar: "Calendar"
        case .focus: "Focus"
        case .keepAwake: "Keep awake and controls"
        case .network: "Network"
        case .notice: "Notices"
        }
    }

    /// Kinds that can never be switched off.
    static func isAlwaysOn(_ kind: ActivityKind) -> Bool { kind == .notice }
}
