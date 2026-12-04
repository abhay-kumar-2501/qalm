import Foundation

// Autopilot's shared settings (10A.4 budgets, 10A.5 app access, files and audit, 10A.3 named
// places, 10A.2 plan card, 11.1 the Autopilot pane). The engine (QalmAutopilot), the tools
// (QalmAutopilotTools) and the Settings pane (QalmAutopilotUI) read and write exactly these keys
// and value types, so the pane cannot write a name the engine never reads. Keys only one target
// uses stay in that target.

// MARK: - App access

/// Per-app access level (10A.5 App access). Ordered: each level includes the ones before it.
public enum AutopilotAppAccessLevel: String, Codable, Sendable, CaseIterable, Comparable {
    /// Never touched: not launched, not read, not acted on.
    case deny
    /// May be opened (`apps_open`, `documents_open`), nothing else.
    case launch
    /// AX read and window screenshots as well.
    case read
    /// AX actions as well.
    case act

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
        case .deny: "A background task never opens or touches it."
        case .launch: "A background task may open it and nothing more."
        case .read: "A background task may read its windows and take screenshots."
        case .act: "A background task may press, type and choose menu items in it."
        }
    }
}

/// The built-in access levels of 10A.5. The engine enforces them and the Settings pane shows
/// them; the user's choices (`autopilotAppAccess`) are stored on top.
public enum AutopilotAppAccessDefaults {
    /// qalm's own bundle ID (scripts/build-app.sh): never a target, so the agent cannot answer
    /// its own confirmations.
    public static let ownBundleID = "dev.qalm.qalm"

    /// `act` by default.
    public static let act: Set<String> = [
        "com.apple.finder", "com.apple.iCal", "com.apple.reminders", "com.apple.Notes", "com.apple.mail",
        "com.apple.Safari", "com.apple.Music", "com.spotify.client", "com.apple.TextEdit", "com.apple.Preview",
        "com.apple.iWork.Pages", "com.apple.iWork.Numbers", "com.apple.iWork.Keynote",
    ]

    /// `launch` by default: Terminal and code editors (and every `com.jetbrains.` app).
    public static let launch: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.sublimetext.4", "com.apple.dt.Xcode",
        "com.jetbrains.intellij", "com.jetbrains.pycharm", "com.jetbrains.WebStorm", "com.panic.Nova",
    ]

    /// Denied by default, with the reason shown to the user: password managers, keychains,
    /// System Settings and the system's permission and authentication dialogs.
    public static let deny: [String: String] = [
        "com.apple.Passwords": "a password manager",
        "com.apple.keychainaccess": "a password manager",
        "com.1password.1password": "a password manager",
        "com.1password.1password7": "a password manager",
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

    /// Why `bundleID` is denied by default, or nil. `category` is its `LSApplicationCategoryType`.
    public static func denyReason(for bundleID: String, category: String? = nil) -> String? {
        if bundleID == ownBundleID { return "qalm itself" }
        if let why = deny[bundleID] { return why }
        if let category, let why = deniedCategories[category] { return why }
        return nil
    }

    /// The built-in level; nil for an unlisted app (the engine asks on first use).
    public static func level(for bundleID: String, category: String? = nil) -> AutopilotAppAccessLevel? {
        if denyReason(for: bundleID, category: category) != nil { return .deny }
        if act.contains(bundleID) { return .act }
        if launch.contains(bundleID) || bundleID.hasPrefix("com.jetbrains.") { return .launch }
        return nil
    }

    /// Lifting a default `deny` takes a visit to Settings and a warning (10A.5); the pane then
    /// lists the app in `autopilotDeniedAppOverrides` as well as in `autopilotAppAccess`.
    public static func needsWarning(bundleID: String, to level: AutopilotAppAccessLevel, category: String? = nil) -> Bool {
        level != .deny && denyReason(for: bundleID, category: category) != nil
    }
}

// MARK: - Named places

/// One named place (10A.3): "Project X", "the team doc", "my focus playlist", "my professor".
public struct AutopilotPlace: Codable, Sendable, Equatable, Identifiable {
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
    /// A path, an address, a playlist name or URI, a bundle identifier or an email address.
    public var target: String
    /// Names are unique ignoring case.
    public var id: String { name.lowercased() }

    public init(name: String, kind: Kind, target: String) {
        self.name = name
        self.kind = kind
        self.target = target
    }
}

// MARK: - Prices

/// US dollars per million tokens for one model (10A.4: "a price table in settings").
public struct AutopilotModelPrice: Codable, Sendable, Equatable, Identifiable {
    public var model: String
    public var inputPerMTok: Double
    public var outputPerMTok: Double
    public var cacheWritePerMTok: Double
    public var cacheReadPerMTok: Double
    /// Prompts above this many input tokens bill at the `long…` rates instead. Nil: one rate.
    public var longContextThreshold: Int?
    public var longInputPerMTok: Double?
    public var longOutputPerMTok: Double?
    public var id: String { model }

    /// Cache rates default to the 5-minute-TTL ratios of input: writes 1.25x, reads 0.1x.
    public init(model: String, inputPerMTok: Double, outputPerMTok: Double, cacheWritePerMTok: Double? = nil,
                cacheReadPerMTok: Double? = nil, longContextThreshold: Int? = nil, longInputPerMTok: Double? = nil,
                longOutputPerMTok: Double? = nil) {
        self.model = model
        self.inputPerMTok = inputPerMTok
        self.outputPerMTok = outputPerMTok
        self.cacheWritePerMTok = cacheWritePerMTok ?? inputPerMTok * 1.25
        self.cacheReadPerMTok = cacheReadPerMTok ?? inputPerMTok * 0.1
        self.longContextThreshold = longContextThreshold
        self.longInputPerMTok = longInputPerMTok
        self.longOutputPerMTok = longOutputPerMTok
    }

    /// Whether every rate is a positive, finite number. A row with a zero or negative rate would
    /// make a task look free (or negative) and so never trip the cost budgets.
    public var isUsable: Bool {
        let rates = [inputPerMTok, outputPerMTok, cacheWritePerMTok, cacheReadPerMTok]
            + [longInputPerMTok, longOutputPerMTok].compactMap { $0 }
        return rates.allSatisfy { $0.isFinite && $0 > 0 }
    }

    /// Cost of one response's `usage` in US dollars.
    public func cost(of usage: Usage) -> Double {
        let promptTokens = usage.inputTokens + usage.cacheReadInputTokens + usage.cacheCreationInputTokens
        var input = inputPerMTok, output = outputPerMTok, write = cacheWritePerMTok, read = cacheReadPerMTok
        if let threshold = longContextThreshold, promptTokens > threshold,
           let longIn = longInputPerMTok, let longOut = longOutputPerMTok {
            // Scale the cache rates with the input rate so their ratio to input holds.
            let factor = inputPerMTok > 0 ? longIn / inputPerMTok : 1
            input = longIn
            output = longOut
            write *= factor
            read *= factor
        }
        let dollars = Double(usage.inputTokens) * input
            + Double(usage.outputTokens) * output
            + Double(usage.cacheCreationInputTokens) * write
            + Double(usage.cacheReadInputTokens) * read
        return dollars / 1_000_000
    }
}

/// The price table the Settings pane edits and the engine charges by.
public struct AutopilotPriceTable: Codable, Sendable, Equatable {
    /// One row per model, in the order the pane shows them.
    public var rows: [AutopilotModelPrice]

    public init(rows: [AutopilotModelPrice]) { self.rows = rows }

    /// From the `claude-api` skill's model table (cached 2026-11-03): Opus 5.5 $4 / $20, cache
    /// reads $0.20; Haiku 5.5 $0.10 / $0.50 up to 100K prompt tokens and $0.50 / $2.50 above.
    /// Cache writes 1.25x input (5-minute TTL, the only TTL qalm uses). Haiku's cache read is
    /// the generic 0.1x of input (the skill quotes no Haiku-specific value).
    public static let defaults = AutopilotPriceTable(rows: [
        AutopilotModelPrice(model: ClaudeModel.opus.rawValue, inputPerMTok: 4.00, outputPerMTok: 20.00,
                            cacheWritePerMTok: 5.00, cacheReadPerMTok: 0.20),
        AutopilotModelPrice(model: ClaudeModel.haiku.rawValue, inputPerMTok: 0.10, outputPerMTok: 0.50,
                            cacheWritePerMTok: 0.125, cacheReadPerMTok: 0.01, longContextThreshold: 100_000,
                            longInputPerMTok: 0.50, longOutputPerMTok: 2.50),
        // Sonnet 5.5 (r3: the verifier's escalation model): $2 / $10, cache reads $0.10.
        AutopilotModelPrice(model: ClaudeModel.sonnet.rawValue, inputPerMTok: 2.00, outputPerMTok: 10.00,
                            cacheWritePerMTok: 2.50, cacheReadPerMTok: 0.10),
    ])

    /// The row for `model`. A model with no row is priced as the default model (this table's
    /// row, else the built-in one), so a missing or removed row never makes a task look free.
    /// Rows with a zero, negative or non-finite rate are ignored (see `isUsable`).
    public func price(for model: String) -> AutopilotModelPrice {
        let opus = ClaudeModel.opus.rawValue
        let usable = rows.filter(\.isUsable)
        return usable.first { $0.model == model }
            ?? Self.defaults.rows.first { $0.model == model }
            ?? usable.first { $0.model == opus }
            ?? Self.defaults.rows[0]
    }

    public func cost(of usage: Usage, model: String) -> Double { price(for: model).cost(of: usage) }

    /// The table with `price` added, or replacing the row of the same model.
    public func upserting(_ price: AutopilotModelPrice) -> AutopilotPriceTable {
        var copy = self
        if let index = copy.rows.firstIndex(where: { $0.model == price.model }) { copy.rows[index] = price } else { copy.rows.append(price) }
        return copy
    }
}

// MARK: - Folders

public enum AutopilotRoots {
    /// Desktop, Documents and Downloads (10A.5 Files), stored with `~`.
    public static let defaults = ["~/Desktop", "~/Documents", "~/Downloads"]

    /// Expands `~` and standardises each stored root.
    public static func resolved(_ paths: [String]) -> [URL] {
        paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL }
    }
}

// MARK: - Ranges

/// What the pane offers and the engine clamps to.
public enum AutopilotSettingRanges {
    public static let toolRounds = 5...100
    public static let activeSeconds: ClosedRange<Double> = 60...3600
    public static let taskUSD: ClosedRange<Double> = 0.05...5.0
    public static let dailyUSD: ClosedRange<Double> = 0.5...50.0
    public static let logRetentionDays = 1...90
    public static let logMaxMegabytes = 20...1000
    public static let parallelTasks = 1...3
}

// MARK: - Keys

public extension SettingKey where Value == Int {
    /// `autopilot.budget.toolRounds`: tool rounds per task before it pauses and asks (10A.4: 25).
    static var autopilotToolRounds: SettingKey<Int> { SettingKey("autopilot.budget.toolRounds", default: 25) }
    /// `autopilot.log.retentionDays`: task logs older than this go to the Trash (10A.5: 30).
    static var autopilotLogRetentionDays: SettingKey<Int> { SettingKey("autopilot.log.retentionDays", default: 30) }
    /// `autopilot.log.maxMB`: the oldest task logs beyond this size go to the Trash (10A.5: 200).
    static var autopilotLogMaxMegabytes: SettingKey<Int> { SettingKey("autopilot.log.maxMB", default: 200) }
    /// `autopilot.parallel.maxTasks`: tasks running at once (Phase 4 §4.3: 3; 1 is one at a time).
    static var autopilotParallelMaxTasks: SettingKey<Int> { SettingKey("autopilot.parallel.maxTasks", default: 3) }
}

public extension SettingKey where Value == Double {
    /// `autopilot.budget.activeSeconds`: active time per task; waiting for the user does not
    /// count (10A.4: 5 minutes). The pane edits it in minutes.
    static var autopilotActiveSeconds: SettingKey<Double> { SettingKey("autopilot.budget.activeSeconds", default: 300) }
    /// `autopilot.budget.taskUSD`: cost ceiling per task in US dollars (10A.4: $0.50).
    static var autopilotTaskUSD: SettingKey<Double> { SettingKey("autopilot.budget.taskUSD", default: 0.50) }
    /// `autopilot.budget.dailyUSD`: cost ceiling per day across tasks (10A.4: $5).
    static var autopilotDailyUSD: SettingKey<Double> { SettingKey("autopilot.budget.dailyUSD", default: 5.00) }
}

public extension SettingKey where Value == AutopilotPriceTable {
    /// `autopilot.priceTable`: the model prices behind the cost readout and the cost budgets.
    static var autopilotPriceTable: SettingKey<AutopilotPriceTable> { SettingKey("autopilot.priceTable", default: .defaults) }
}

public extension SettingKey where Value == [String] {
    /// `autopilot.allowedRoots`: folders Autopilot may use, as paths (`~` allowed).
    static var autopilotAllowedRoots: SettingKey<[String]> { SettingKey("autopilot.allowedRoots", default: AutopilotRoots.defaults) }
    /// `autopilot.deniedAppOverrides`: bundle IDs whose default `deny` the user lifted in
    /// Settings after the warning. Only the pane writes it; the agent cannot.
    static var autopilotDeniedAppOverrides: SettingKey<[String]> { SettingKey("autopilot.deniedAppOverrides", default: []) }
}

public extension SettingKey where Value == [String: AutopilotAppAccessLevel] {
    /// `autopilot.appAccess`: the user's per-app choices by bundle ID, on top of the defaults.
    /// Written by the pane and by the engine's first-use question; never by the agent.
    static var autopilotAppAccess: SettingKey<[String: AutopilotAppAccessLevel]> { SettingKey("autopilot.appAccess", default: [:]) }
}

public extension SettingKey where Value == [AutopilotPlace] {
    /// `autopilot.places`: the user-editable alias list (10A.3 Named places).
    static var autopilotPlaces: SettingKey<[AutopilotPlace]> { SettingKey("autopilot.places", default: []) }
}

public extension SettingKey where Value == Bool {
    /// `autopilot.neverSendScreenshots`: switches tier 3 off (10A.5).
    static var autopilotNeverSendScreenshots: SettingKey<Bool> { SettingKey("autopilot.neverSendScreenshots", default: false) }
    /// `autopilot.skipPlanCard`: "Skip the plan card for tasks that only use direct APIs and
    /// need no confirmation" (10A.2). Default off.
    static var autopilotSkipPlanCard: SettingKey<Bool> { SettingKey("autopilot.skipPlanCard", default: false) }
    /// `autopilot.contacts.enabled`: "Let Autopilot look up contacts" (11.3). Default off.
    static var autopilotContactsEnabled: SettingKey<Bool> { SettingKey("autopilot.contacts.enabled", default: false) }
    /// `autopilot.mail.openDrafts`: open new drafts in Mail rather than only saving them.
    static var autopilotOpenMailDrafts: SettingKey<Bool> { SettingKey("autopilot.mail.openDrafts", default: false) }
    /// `autopilot.log.saveScreenshots`: keep the screenshots Autopilot takes as evidence beside
    /// the task log. Default off: screenshots are used for the step and never written to disk.
    static var autopilotSaveScreenshotEvidence: SettingKey<Bool> { SettingKey("autopilot.log.saveScreenshots", default: false) }
}

// MARK: - Autonomy and rate limits (Autopilot v3 PRD 8.1, 8.2, 9.9)

/// The rate limits of PRD 8.2: independent of grants, editable downwards freely; raising one
/// above its default shows a warning in the pane.
public enum AutopilotRateLimits {
    /// Outward actions per task.
    public static let outwardPerTask = 20
    /// Outward actions per day, across tasks.
    public static let outwardPerDay = 100
    /// Outward actions per minute.
    public static let outwardPerMinute = 5
    /// File operations per task before a second bulk preview.
    public static let fileOpsPerTask = 500

    public static let outwardPerTaskRange = 1...200
    public static let outwardPerDayRange = 1...1000
    public static let outwardPerMinuteRange = 1...60
    public static let fileOpsPerTaskRange = 10...5000

    /// True when `value` raises a limit above its built-in default (the pane warns).
    public static func isRaised(_ value: Int, default builtIn: Int) -> Bool { value > builtIn }
}

public extension SettingKey where Value == AutonomyLevel {
    /// `autopilot.autonomy.level`: the default autonomy level (PRD 8.1; default level 2,
    /// "Confirm outward and irreversible"). A task may override it on its plan card.
    static var autopilotAutonomyLevel: SettingKey<AutonomyLevel> { SettingKey("autopilot.autonomy.level", default: .confirmOutward) }
}

public extension SettingKey where Value == Int {
    /// `autopilot.rate.outwardPerTask` (PRD 8.2: 20).
    static var autopilotOutwardPerTask: SettingKey<Int> { SettingKey("autopilot.rate.outwardPerTask", default: AutopilotRateLimits.outwardPerTask) }
    /// `autopilot.rate.outwardPerDay` (PRD 8.2: 100).
    static var autopilotOutwardPerDay: SettingKey<Int> { SettingKey("autopilot.rate.outwardPerDay", default: AutopilotRateLimits.outwardPerDay) }
    /// `autopilot.rate.outwardPerMinute` (PRD 8.2: 5).
    static var autopilotOutwardPerMinute: SettingKey<Int> { SettingKey("autopilot.rate.outwardPerMinute", default: AutopilotRateLimits.outwardPerMinute) }
    /// `autopilot.rate.fileOpsPerTask` (PRD 8.2: 500 before a second bulk preview).
    static var autopilotFileOpsPerTask: SettingKey<Int> { SettingKey("autopilot.rate.fileOpsPerTask", default: AutopilotRateLimits.fileOpsPerTask) }
}
