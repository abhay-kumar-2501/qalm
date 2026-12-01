import AppKit
import Foundation
import QalmCore

/// Per-app access level (10A.5 App access). Ordered: each level includes the ones before it.
public enum AppAccessLevel: String, Codable, Sendable, CaseIterable, Comparable {
    /// Never touched: not launched, not read, not acted on.
    case deny
    /// May be opened (`apps_open`, `documents_open`), nothing else.
    case launch
    /// AX read and window screenshots as well.
    case read
    /// AX actions as well.
    case act

    private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public static func < (lhs: AppAccessLevel, rhs: AppAccessLevel) -> Bool { lhs.rank < rhs.rank }
}

/// Where a level came from, for the reason the user sees.
public enum AppAccessSource: Sendable, Equatable {
    /// qalm itself: refused as a target so the agent cannot answer its own confirmations.
    case ownApp
    /// A default deny (password manager, finance app, System Settings, an auth dialog).
    case defaultDeny(String)
    case defaultLevel
    case userChoice
    /// Unlisted and not yet asked: the engine asks on first use.
    case unlisted
}

public struct AppAccessDecision: Sendable, Equatable {
    public var level: AppAccessLevel?
    public var source: AppAccessSource
}

/// Resolves the access level for a bundle ID from the fixed defaults and the user's choices.
public struct AppAccessPolicy: Sendable {
    /// qalm's own bundle ID (scripts/build-app.sh).
    public static let ownBundleID = "dev.qalm.qalm"

    /// `act` by default (10A.5).
    public static let actByDefault: Set<String> = [
        "com.apple.finder", "com.apple.iCal", "com.apple.reminders", "com.apple.Notes", "com.apple.mail",
        "com.apple.Safari", "com.apple.Music", "com.spotify.client", "com.apple.TextEdit", "com.apple.Preview",
        "com.apple.iWork.Pages", "com.apple.iWork.Numbers", "com.apple.iWork.Keynote",
    ]

    /// `launch` by default: Terminal and code editors.
    public static let launchByDefault: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.sublimetext.4", "com.apple.dt.Xcode",
        "com.jetbrains.intellij", "com.jetbrains.pycharm", "com.jetbrains.WebStorm", "com.panic.Nova",
    ]

    /// Denied by default, with the reason shown to the user: password managers, keychains,
    /// System Settings and the system's permission and authentication dialogs.
    public static let deniedByDefault: [String: String] = [
        "com.apple.Passwords": "a password manager",
        "com.apple.keychainaccess": "a password manager",
        "com.1password.1password": "a password manager",
        "com.agilebits.onepassword7": "a password manager",
        "com.agilebits.onepassword-osx": "a password manager",
        "com.bitwarden.desktop": "a password manager",
        "com.dashlane.dashlanephonefinal": "a password manager",
        "com.dashlane.Dashlane": "a password manager",
        "com.lastpass.LastPass": "a password manager",
        "org.keepassxc.keepassxc": "a password manager",
        "in.sinew.Enpass-Desktop": "a password manager",
        "com.apple.systempreferences": "System Settings",
        "com.apple.Settings": "System Settings",
        "com.apple.SecurityAgent": "a system authentication dialog",
        "com.apple.LocalAuthentication.UIAgent": "a system authentication dialog",
        "com.apple.coreservices.uiagent": "a system dialog",
        "com.apple.UserNotificationCenter": "a system dialog",
        "com.apple.tccd": "a system permission dialog",
        "com.apple.accessibility.universalAccessAuthWarn": "a system permission dialog",
        "com.apple.ScreenContinuity": "a system dialog",
    ]

    /// `LSApplicationCategoryType` values denied by default.
    public static let deniedCategories: [String: String] = ["public.app-category.finance": "a finance app"]

    public var userChoices: [String: AppAccessLevel]
    public var deniedOverrides: Set<String>
    /// Looks up an app's `LSApplicationCategoryType`; injectable for tests.
    public var category: @Sendable (String) -> String?

    public init(userChoices: [String: AppAccessLevel] = [:], deniedOverrides: Set<String> = [],
                category: @escaping @Sendable (String) -> String? = AppAccessPolicy.liveCategory) {
        self.userChoices = userChoices
        self.deniedOverrides = deniedOverrides
        self.category = category
    }

    public func decision(for bundleID: String) -> AppAccessDecision {
        if bundleID == Self.ownBundleID { return AppAccessDecision(level: .deny, source: .ownApp) }
        if let why = defaultDenyReason(bundleID), !deniedOverrides.contains(bundleID) {
            return AppAccessDecision(level: .deny, source: .defaultDeny(why))
        }
        if let choice = userChoices[bundleID] { return AppAccessDecision(level: choice, source: .userChoice) }
        if defaultDenyReason(bundleID) != nil {
            // Override listed but no level chosen yet: ask, like an unlisted app.
            return AppAccessDecision(level: nil, source: .unlisted)
        }
        if Self.actByDefault.contains(bundleID) { return AppAccessDecision(level: .act, source: .defaultLevel) }
        if Self.launchByDefault.contains(bundleID) { return AppAccessDecision(level: .launch, source: .defaultLevel) }
        return AppAccessDecision(level: nil, source: .unlisted)
    }

    func defaultDenyReason(_ bundleID: String) -> String? {
        if let why = Self.deniedByDefault[bundleID] { return why }
        if let cat = category(bundleID), let why = Self.deniedCategories[cat] { return why }
        return nil
    }

    /// Reads `LSApplicationCategoryType` from the app's Info.plist through Launch Services.
    public static let liveCategory: @Sendable (String) -> String? = { bundleID in
        guard let url = NSWorkspaceBridge.urlForApplication(bundleID),
              let bundle = Bundle(url: url) else { return nil }
        return bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
    }
}

enum NSWorkspaceBridge {
    static func urlForApplication(_ bundleID: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }
}
