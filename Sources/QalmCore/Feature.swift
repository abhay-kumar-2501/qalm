import AppKit
import SwiftUI

public enum FeatureID: String, Codable, Sendable, CaseIterable {
    case launcher, claude, windows, clipboard          // v1
    case island, telemetry, scale, capture, control, time, autopilot, automations, sensors     // v2

    /// Whether the feature is on until the user says otherwise. Background tasks and automations
    /// act on the Mac by themselves, so they start off; everything else starts on.
    public var defaultEnabled: Bool {
        switch self {
        case .autopilot, .automations: false
        default: true
        }
    }
}

@MainActor public protocol FeatureModule: AnyObject {
    static var id: FeatureID { get }
    /// Declare hotkeys and setting keys here. Must not start timers, observers or queries.
    init(context: AppContext)
    /// Called when the feature is enabled (at launch or from Settings).
    func start()
    /// Must stop every timer, observer, query and task and close every window the feature owns.
    func stop()
    var commandProviders: [any CommandProvider] { get }
    func makeSettingsView() -> AnyView?          // SwiftUI pane shown in Settings
    /// Whether `makeSettingsView()` returns a view. Settings asks this to list its panes without
    /// building every feature's view and models; only a feature that returns nil overrides it.
    var hasSettingsView: Bool { get }
    func menuItems() -> [NSMenuItem]             // items for the status menu
}

public extension FeatureModule {
    var hasSettingsView: Bool { true }
}

@MainActor public final class AppContext {
    public let hotkeys: any HotkeyRegistering
    public let settings: any SettingsStoring
    public let secrets: any SecretStoring
    public let permissions: any PermissionChecking
    public let commandBar: any CommandBarHosting
    public let confirm: any ConfirmationPresenting
    public let keystrokes: any KeystrokePosting
    public let pasteboardGuard: PasteboardGuard
    public let fileSearch: any FileSearching
    public let power: any PowerStateProviding
    public let log: Log
    /// Opens Settings or onboarding. The app shell replaces the default (which opens nothing)
    /// right after building the context, before any feature starts.
    public var navigator: any AppNavigating

    // v2 (spec 3.2). `sensors`, `activities` and `force` are set by the shell before any feature
    // starts, like `navigator`, so Core needs no knowledge of QalmSensors.

    /// Default `NoSensors()`; the shell installs `LiveSensorHub` (and `NoSensors` again when
    /// `feature.sensors.enabled` is off, whose empty catalogue every consumer shows as "sensors off").
    public var sensors: any SensorHubProviding
    /// Default `ActivityCenter()`; always present. With the Island off a post costs nothing.
    public var activities: any ActivityPosting
    /// Default `NoTrackpadForce()`; installed with the hub. Only QalmScale may start it.
    public var force: any TrackpadForceProviding
    /// The verb registry (3.7).
    public let verbs: any VerbRegistering
    /// Default `NoAutopilot()`; the Autopilot engine installs itself (3.8).
    public var autopilot: any AutopilotControlling
    /// Where QalmAutopilotTools hands its tools to the engine (3.8). Addition to 3.2.
    public let autopilotTools: any AutopilotToolRegistering
    /// Appearance setting and accessibility flags (5.7).
    public let hud: HUDEnvironment
    /// One-time notices, routed to the Island or a HUD panel (3.6).
    public var notices: any NoticePresenting
    /// The folder that holds `settings.json` and every other file the app keeps
    /// (`~/Library/Application Support/qalm` in the app, a temporary folder in tests). Features
    /// put their files here instead of a hard-coded path; `ensureDirectory(_:)` creates it.
    public let settingsDirectory: URL
    /// Default nil; the Launcher installs itself while it runs. Addition to 3.2.
    public var scriptResolver: (any ScriptResolving)?
    /// The one paste-back path every feature shares (emoji, answers, snippets, Claude Replace),
    /// so a paste soon after another still restores the user's own clipboard.
    public private(set) lazy var pasteBack: PasteBack = PasteBack(context: self)

    public init(hotkeys: any HotkeyRegistering,
                settings: any SettingsStoring,
                secrets: any SecretStoring,
                permissions: any PermissionChecking,
                commandBar: any CommandBarHosting,
                confirm: any ConfirmationPresenting,
                keystrokes: any KeystrokePosting,
                pasteboardGuard: PasteboardGuard,
                fileSearch: any FileSearching,
                power: any PowerStateProviding,
                log: Log,
                navigator: (any AppNavigating)? = nil,
                sensors: (any SensorHubProviding)? = nil,
                activities: (any ActivityPosting)? = nil,
                force: (any TrackpadForceProviding)? = nil,
                verbs: (any VerbRegistering)? = nil,
                autopilot: (any AutopilotControlling)? = nil,
                autopilotTools: (any AutopilotToolRegistering)? = nil,
                hud: HUDEnvironment? = nil,
                notices: (any NoticePresenting)? = nil,
                settingsDirectory: URL) {
        self.hotkeys = hotkeys
        self.settings = settings
        self.secrets = secrets
        self.permissions = permissions
        self.commandBar = commandBar
        self.confirm = confirm
        self.keystrokes = keystrokes
        self.pasteboardGuard = pasteboardGuard
        self.fileSearch = fileSearch
        self.power = power
        self.log = log
        self.navigator = navigator ?? NoAppNavigation()
        self.sensors = sensors ?? NoSensors()
        let activities = activities ?? ActivityCenter()
        self.activities = activities
        self.force = force ?? NoTrackpadForce()
        self.verbs = verbs ?? VerbRegistry(settings: settings, log: log)
        self.autopilot = autopilot ?? NoAutopilot()
        self.autopilotTools = autopilotTools ?? AutopilotToolRegistry()
        self.hud = hud ?? HUDEnvironment(settings: settings, observeSystem: false)
        self.notices = notices ?? NoticeCenter(activities: activities)
        self.settingsDirectory = settingsDirectory
    }

    /// The folder the real app uses. Only `live` defaults to it; every other context must be given a folder.
    public static var liveSettingsDirectory: URL { SettingsStore.defaultDirectory }

    /// Builds the production context: settings in Application Support, the login Keychain,
    /// Carbon hotkeys, the real command bar and so on. Call once, from the app shell.
    public static func live(settingsDirectory: URL = AppContext.liveSettingsDirectory) -> AppContext {
        let log = Log()
        let settings = SettingsStore(directory: settingsDirectory, log: log)
        let permissions = PermissionCenter()
        return AppContext(
            hotkeys: HotkeyCenter(settings: settings, log: log),
            settings: settings,
            secrets: KeychainStore(),
            permissions: permissions,
            commandBar: CommandBarController(),
            confirm: ConfirmationPresenter(),
            keystrokes: KeystrokePoster(),
            pasteboardGuard: PasteboardGuard(),
            fileSearch: FileSearch(),
            power: PowerState(),
            log: log,
            hud: HUDEnvironment(settings: settings),
            settingsDirectory: settingsDirectory)
    }
}

public extension SettingKey where Value == Bool {
    /// `feature.<id>.enabled`, default `id.defaultEnabled`. The app shell starts and stops features
    /// from it; `HotkeyCenter` observes it and unregisters a disabled feature's hotkeys. A saved
    /// value always wins over the default.
    static func featureEnabled(_ id: FeatureID) -> SettingKey<Bool> {
        SettingKey<Bool>("feature.\(id.rawValue).enabled", default: id.defaultEnabled)
    }
}
