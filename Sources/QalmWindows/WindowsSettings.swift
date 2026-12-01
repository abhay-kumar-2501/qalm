import QalmCore

/// How the switcher lays out its windows (design spec 4.4).
enum SwitcherStyle: String, Codable, Sendable, CaseIterable {
    case list, grid
}

/// Setting keys of the Windows feature (design spec 10).
extension SettingKey where Value == Bool {
    /// "Show where the window lands": the accent outline after a snap.
    static var windowsSnapGhost: SettingKey<Bool> { SettingKey<Bool>("windows.snapGhost", default: true) }
    /// "Live window previews in the switcher": grid tiles captured with ScreenCaptureKit.
    static var windowsThumbnails: SettingKey<Bool> { SettingKey<Bool>("windows.thumbnails", default: false) }
}

extension SettingKey where Value == SwitcherStyle {
    /// List or grid; grid is offered only with Screen Recording and `windows.thumbnails` on.
    static var windowsSwitcherStyle: SettingKey<SwitcherStyle> {
        SettingKey<SwitcherStyle>("windows.switcherStyle", default: .list)
    }
}

enum WindowsSettings {
    /// The caption under the thumbnails toggle, verbatim from the spec.
    static let thumbnailsCaption =
        "Uses Screen Recording. macOS may show its screen-capture indicator while the switcher is open."

    /// Grid mode needs both the permission and the opt-in.
    static func gridAvailable(screenRecording: PermissionStatus, thumbnails: Bool) -> Bool {
        screenRecording == .granted && thumbnails
    }
}
