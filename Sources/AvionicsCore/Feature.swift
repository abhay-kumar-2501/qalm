import AppKit
import SwiftUI

public enum FeatureID: String, Codable, Sendable, CaseIterable {
    case launcher, claude, windows, clipboard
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
    func menuItems() -> [NSMenuItem]             // items for the status menu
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
                navigator: (any AppNavigating)? = nil) {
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
    }

    /// Builds the production context: settings in Application Support, the login Keychain,
    /// Carbon hotkeys, the real command bar and so on. Call once, from the app shell.
    public static func live(settingsDirectory: URL = SettingsStore.defaultDirectory) -> AppContext {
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
            log: log)
    }
}

public extension SettingKey where Value == Bool {
    /// `feature.<id>.enabled`, default `true`. The app shell starts and stops features from it;
    /// `HotkeyCenter` observes it and unregisters a disabled feature's hotkeys.
    static func featureEnabled(_ id: FeatureID) -> SettingKey<Bool> {
        SettingKey<Bool>("feature.\(id.rawValue).enabled", default: true)
    }
}
