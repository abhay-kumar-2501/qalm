import AppKit
import Foundation
import QalmCore

// The level type (`AutopilotAppAccessLevel`) and the default tables (`AutopilotAppAccessDefaults`)
// live in Core, so the Settings pane shows exactly what the engine enforces.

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
    public var level: AutopilotAppAccessLevel?
    public var source: AppAccessSource
}

/// Resolves the access level for a bundle ID from the fixed defaults and the user's choices.
public struct AppAccessPolicy: Sendable {
    /// qalm's own bundle ID (scripts/build-app.sh).
    public static var ownBundleID: String { AutopilotAppAccessDefaults.ownBundleID }

    public var userChoices: [String: AutopilotAppAccessLevel]
    public var deniedOverrides: Set<String>
    /// Looks up an app's `LSApplicationCategoryType`; injectable for tests.
    public var category: @Sendable (String) -> String?

    public init(userChoices: [String: AutopilotAppAccessLevel] = [:], deniedOverrides: Set<String> = [],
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
        if let level = AutopilotAppAccessDefaults.level(for: bundleID) {
            return AppAccessDecision(level: level, source: .defaultLevel)
        }
        return AppAccessDecision(level: nil, source: .unlisted)
    }

    func defaultDenyReason(_ bundleID: String) -> String? {
        if let why = AutopilotAppAccessDefaults.deny[bundleID] { return why }
        return category(bundleID).flatMap { AutopilotAppAccessDefaults.deniedCategories[$0] }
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
