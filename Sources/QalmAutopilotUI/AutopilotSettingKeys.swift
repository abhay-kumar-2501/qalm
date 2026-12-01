import Foundation
import QalmCore

// The values the Autopilot settings pane edits (10A.4 budgets, 10A.5 app access and files,
// 11.1 pane contents). The engine (F) reads the same keys; the names are the contract between the
// two targets until Core carries them (see the PR's "Core change requests").

/// Per-app access level (10A.5 App access).
public enum AppAccessLevel: String, Codable, Sendable, CaseIterable, Comparable {
    case deny, launch, read, act

    private var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }

    public var title: String {
        switch self {
        case .deny: "Deny"
        case .launch: "Open only"
        case .read: "Read"
        case .act: "Act"
        }
    }

    public var explanation: String {
        switch self {
        case .deny: "Autopilot never opens or touches it."
        case .launch: "Autopilot may open it and nothing more."
        case .read: "Autopilot may read its windows and take screenshots."
        case .act: "Autopilot may press, type and choose menu items in it."
        }
    }
}

/// The defaults of 10A.5; the user's choices are stored on top of them.
public enum AppAccessDefaults {
    public static let act: [String] = [
        "com.apple.finder", "com.apple.iCal", "com.apple.reminders", "com.apple.Notes", "com.apple.mail", "com.apple.Safari",
        "com.apple.Music", "com.spotify.client", "com.apple.TextEdit", "com.apple.Preview",
        "com.apple.iWork.Pages", "com.apple.iWork.Numbers", "com.apple.iWork.Keynote",
    ]
    public static let launch: [String] = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.sublimetext.4",
        "com.todesktop.230313mzl4w4u92", "dev.zed.Zed",
    ]
    public static let deny: [String] = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.apple.systempreferences",
        "com.1password.1password", "com.1password.1password7", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "org.keepassxc.keepassxc", "com.lastpass.LastPass", "com.dashlane.dashlanephonefinal",
    ]
    public static let financeCategory = "public.app-category.finance"

    /// The built-in level. `category` is the app's `LSApplicationCategoryType`; the finance
    /// category is denied, an app that is not listed has no default (it asks on first use).
    public static func level(for bundleID: String, category: String? = nil) -> AppAccessLevel? {
        if deny.contains(bundleID) || category == financeCategory { return .deny }
        if act.contains(bundleID) { return .act }
        if launch.contains(bundleID) || bundleID.hasPrefix("com.jetbrains.") { return .launch }
        return nil
    }

    /// The level that applies: the user's choice, else the default.
    public static func effective(_ bundleID: String, overrides: [String: String], category: String? = nil) -> AppAccessLevel? {
        if let raw = overrides[bundleID], let level = AppAccessLevel(rawValue: raw) { return level }
        return level(for: bundleID, category: category)
    }

    /// Changing a default `deny` to anything else needs a visit to Settings and a warning (10A.5).
    public static func needsWarning(bundleID: String, to level: AppAccessLevel, category: String? = nil) -> Bool {
        self.level(for: bundleID, category: category) == .deny && level != .deny
    }
}

/// One alias row, JSON-compatible with `AutopilotPlace` in `QalmAutopilotTools`
/// (`autopilot.places`: name, kind, target).
public struct PlaceEntry: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case folder, file, url, playlist, app, contact

        public var title: String {
            switch self {
            case .folder: "Folder"
            case .file: "File"
            case .url: "Web page"
            case .playlist: "Playlist"
            case .app: "App"
            case .contact: "Person (email)"
            }
        }
    }

    public var name: String
    public var kind: Kind
    public var target: String
    public var id: String { name.lowercased() }

    public init(name: String, kind: Kind, target: String) {
        self.name = name
        self.kind = kind
        self.target = target
    }
}

/// A price line: US dollars per million tokens (10A.4 "a price table in settings").
public struct ModelPrice: Codable, Sendable, Equatable, Identifiable {
    public var model: String
    public var inputPerMTok: Double
    public var outputPerMTok: Double
    public var id: String { model }

    public init(model: String, inputPerMTok: Double, outputPerMTok: Double) {
        self.model = model
        self.inputPerMTok = inputPerMTok
        self.outputPerMTok = outputPerMTok
    }
}

public enum AutopilotSettingKeys {
    public static let skipPlanCard = SettingKey<Bool>("autopilot.skipPlanCard", default: false)
    public static let neverSendScreenshots = SettingKey<Bool>("autopilot.neverSendScreenshots", default: false)
    public static let contactsEnabled = SettingKey<Bool>("autopilot.contacts.enabled", default: false)
    public static let openMailDrafts = SettingKey<Bool>("autopilot.mail.openDrafts", default: false)
    public static let firstRunAcknowledged = SettingKey<Bool>("autopilot.firstRunAcknowledged", default: false)
    public static let showDoneCard = SettingKey<Bool>("autopilot.island.showDoneCard", default: true)

    /// Allowed roots as paths. Default: Desktop, Documents and Downloads.
    public static let allowedRoots = SettingKey<[String]>("autopilot.allowedRoots", default: defaultRoots)
    /// Bundle ID to `AppAccessLevel.rawValue`; only the user's own choices are stored.
    public static let appAccess = SettingKey<[String: String]>("autopilot.appAccess", default: [:])
    public static let places = SettingKey<[PlaceEntry]>("autopilot.places", default: [])

    public static let maxToolRounds = SettingKey<Int>("autopilot.budget.toolRounds", default: 25)
    public static let maxActiveMinutes = SettingKey<Int>("autopilot.budget.activeMinutes", default: 5)
    public static let costCeilingUSD = SettingKey<Double>("autopilot.budget.costUSD", default: 0.50)
    public static let dailyCeilingUSD = SettingKey<Double>("autopilot.budget.dailyUSD", default: 5.0)
    /// Empty means the engine's built-in table.
    public static let priceTable = SettingKey<[ModelPrice]>("autopilot.priceTable", default: [])

    public static let logRetentionDays = SettingKey<Int>("autopilot.log.retentionDays", default: 30)
    public static let logMaxMegabytes = SettingKey<Int>("autopilot.log.maxMB", default: 200)

    public static var defaultRoots: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Desktop", "Documents", "Downloads"].map { home.appendingPathComponent($0).path }
    }

    /// Ranges the pane offers, and the engine should clamp to.
    public static let toolRoundsRange = 5...100
    public static let activeMinutesRange = 1...60
    public static let costRange = 0.05...5.0
    public static let dailyRange = 0.5...50.0
}

/// What leaves the Mac, in plain words (10A.5), for the first-run screen and the settings pane.
public enum AutopilotDisclosure {
    public static let title = "What leaves your Mac"
    public static let paragraphs = [
        "While a task runs, qalm sends the Anthropic API your instruction, the plan, what each tool was asked to do and what it found (file names, text excerpts, window contents) and, for tasks that need to see a window, screenshots of that window.",
        "Nothing else leaves your Mac. Logs stay on your Mac for 30 days.",
        "Autopilot asks before anything it cannot undo, never sends email or messages (it prepares drafts), and never touches passwords, payments or System Settings.",
    ]
    public static var text: String { paragraphs.joined(separator: "\n\n") }
}
