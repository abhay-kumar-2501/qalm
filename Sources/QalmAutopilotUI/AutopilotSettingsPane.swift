import AppKit
import Observation
import QalmCore
import SwiftUI

/// Which folders the user may add to the allowed roots (10A.5 Files: never `~/Library`, hidden
/// folders, `.ssh`, keychains, app bundles, other users' folders).
public enum AllowedFolderRules {
    public static func problem(for url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let url = url.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return "That is not a folder."
        }
        let home = home.standardizedFileURL.resolvingSymlinksInPath()
        if url.path == "/" || url.path == home.path || url.path == "/Users" {
            return "Choose a folder inside your home folder, not the home folder itself."
        }
        if !url.path.hasPrefix(home.path + "/") { return "Only folders inside your own home folder can be allowed." }
        if !AutopilotScope(allowedRoots: [url]).allows(url) {
            return "Hidden folders, Library, keychains and app bundles can never be allowed."
        }
        return nil
    }
}

/// What the pane edits. Every property writes through to the settings store at once, under the
/// Core keys the engine and the tools read (`QalmCore/Autopilot/AutopilotSettings.swift`).
@MainActor @Observable public final class AutopilotSettingsModel {
    @ObservationIgnored private let settings: any SettingsStoring

    public var firstRunAcknowledged: Bool { didSet { settings.set(AutopilotSettingKeys.firstRunAcknowledged, firstRunAcknowledged) } }
    public var neverSendScreenshots: Bool { didSet { settings.set(.autopilotNeverSendScreenshots, neverSendScreenshots) } }
    public var skipPlanCard: Bool { didSet { settings.set(.autopilotSkipPlanCard, skipPlanCard) } }
    public var showDoneCard: Bool { didSet { settings.set(AutopilotSettingKeys.showDoneCard, showDoneCard) } }
    public var contactsEnabled: Bool { didSet { settings.set(.autopilotContactsEnabled, contactsEnabled) } }
    public var openMailDrafts: Bool { didSet { settings.set(.autopilotOpenMailDrafts, openMailDrafts) } }
    public var roots: [String] { didSet { settings.set(.autopilotAllowedRoots, roots) } }
    /// The user's own choices only; the defaults come from `AutopilotAppAccessDefaults`.
    public var access: [String: AutopilotAppAccessLevel] { didSet { settings.set(.autopilotAppAccess, access) } }
    /// Default-deny apps the user lifted after the warning.
    public var deniedOverrides: [String] { didSet { settings.set(.autopilotDeniedAppOverrides, deniedOverrides) } }
    public var places: [AutopilotPlace] { didSet { settings.set(.autopilotPlaces, places) } }
    public var parallelTasks: Int { didSet { settings.set(.autopilotParallelMaxTasks, parallelTasks) } }
    public var toolRounds: Int { didSet { settings.set(.autopilotToolRounds, toolRounds) } }
    /// Shown in minutes; stored as `autopilot.budget.activeSeconds`.
    public var activeMinutes: Int { didSet { settings.set(.autopilotActiveSeconds, Double(activeMinutes) * 60) } }
    public var costCeiling: Double { didSet { settings.set(.autopilotTaskUSD, costCeiling) } }
    public var dailyCeiling: Double { didSet { settings.set(.autopilotDailyUSD, dailyCeiling) } }
    public var prices: [AutopilotModelPrice] { didSet { settings.set(.autopilotPriceTable, AutopilotPriceTable(rows: prices)) } }
    public var logRetentionDays: Int { didSet { settings.set(.autopilotLogRetentionDays, logRetentionDays) } }
    public var logMaxMegabytes: Int { didSet { settings.set(.autopilotLogMaxMegabytes, logMaxMegabytes) } }
    /// The default autonomy level (PRD 8.1); a task may override it on its plan card.
    public var autonomyLevel: AutonomyLevel { didSet { settings.set(.autopilotAutonomyLevel, autonomyLevel) } }
    public var outwardPerTask: Int { didSet { settings.set(.autopilotOutwardPerTask, outwardPerTask) } }
    public var outwardPerDay: Int { didSet { settings.set(.autopilotOutwardPerDay, outwardPerDay) } }
    public var outwardPerMinute: Int { didSet { settings.set(.autopilotOutwardPerMinute, outwardPerMinute) } }
    public var fileOpsPerTask: Int { didSet { settings.set(.autopilotFileOpsPerTask, fileOpsPerTask) } }

    public init(settings: any SettingsStoring) {
        self.settings = settings
        firstRunAcknowledged = settings.get(AutopilotSettingKeys.firstRunAcknowledged)
        neverSendScreenshots = settings.get(.autopilotNeverSendScreenshots)
        skipPlanCard = settings.get(.autopilotSkipPlanCard)
        showDoneCard = settings.get(AutopilotSettingKeys.showDoneCard)
        contactsEnabled = settings.get(.autopilotContactsEnabled)
        openMailDrafts = settings.get(.autopilotOpenMailDrafts)
        roots = settings.get(.autopilotAllowedRoots)
        access = settings.get(.autopilotAppAccess)
        deniedOverrides = settings.get(.autopilotDeniedAppOverrides)
        places = settings.get(.autopilotPlaces)
        parallelTasks = settings.get(.autopilotParallelMaxTasks)
        toolRounds = settings.get(.autopilotToolRounds)
        activeMinutes = max(1, Int((settings.get(.autopilotActiveSeconds) / 60).rounded()))
        costCeiling = settings.get(.autopilotTaskUSD)
        dailyCeiling = settings.get(.autopilotDailyUSD)
        prices = settings.get(.autopilotPriceTable).rows
        logRetentionDays = settings.get(.autopilotLogRetentionDays)
        logMaxMegabytes = settings.get(.autopilotLogMaxMegabytes)
        autonomyLevel = settings.get(.autopilotAutonomyLevel)
        outwardPerTask = settings.get(.autopilotOutwardPerTask)
        outwardPerDay = settings.get(.autopilotOutwardPerDay)
        outwardPerMinute = settings.get(.autopilotOutwardPerMinute)
        fileOpsPerTask = settings.get(.autopilotFileOpsPerTask)
    }

    // MARK: Rate limits

    func rateLimit(_ id: String) -> Int {
        switch id {
        case "perTask": outwardPerTask
        case "perDay": outwardPerDay
        case "perMinute": outwardPerMinute
        default: fileOpsPerTask
        }
    }

    func setRateLimit(_ id: String, _ value: Int) {
        switch id {
        case "perTask": outwardPerTask = value
        case "perDay": outwardPerDay = value
        case "perMinute": outwardPerMinute = value
        default: fileOpsPerTask = value
        }
    }

    var anyRateLimitChanged: Bool { RateLimitRow.all.contains { rateLimit($0.id) != $0.builtIn } }

    func resetRateLimits() { for row in RateLimitRow.all { setRateLimit(row.id, row.builtIn) } }

    // MARK: Folders

    /// Adds a folder; the answer is why not, in words, or nil when it was added.
    @discardableResult
    public func addRoot(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        if let problem = AllowedFolderRules.problem(for: url, home: home) { return problem }
        let path = url.standardizedFileURL.path
        if !resolvedRoots.contains(where: { $0.path == path }) { roots.append(path) }
        return nil
    }

    public func removeRoot(_ path: String) { roots.removeAll { $0 == path } }
    public func resetRoots() { roots = AutopilotRoots.defaults }
    private var resolvedRoots: [URL] { AutopilotRoots.resolved(roots) }

    // MARK: App access

    public struct AccessRow: Identifiable, Equatable, Sendable {
        public var bundleID: String
        public var level: AutopilotAppAccessLevel
        public var isOverride: Bool
        public var defaultLevel: AutopilotAppAccessLevel?
        public var id: String { bundleID }
    }

    /// The defaults, plus every app the user set explicitly.
    public var accessRows: [AccessRow] {
        let known = AutopilotAppAccessDefaults.act.union(AutopilotAppAccessDefaults.launch)
            .union(AutopilotAppAccessDefaults.deny.keys).union(access.keys)
        return known.sorted().compactMap { bundleID in
            guard bundleID != AutopilotAppAccessDefaults.ownBundleID else { return nil }
            let defaultLevel = AutopilotAppAccessDefaults.level(for: bundleID, category: Self.category(of: bundleID))
            guard let level = effectiveLevel(bundleID, defaultLevel: defaultLevel) else { return nil }
            return AccessRow(bundleID: bundleID, level: level, isOverride: access[bundleID] != nil, defaultLevel: defaultLevel)
        }
    }

    /// What the engine applies: a default `deny` holds unless it was lifted here.
    private func effectiveLevel(_ bundleID: String, defaultLevel: AutopilotAppAccessLevel?) -> AutopilotAppAccessLevel? {
        if defaultLevel == .deny, !deniedOverrides.contains(bundleID) { return .deny }
        return access[bundleID] ?? defaultLevel
    }

    /// Whether moving `bundleID` to `level` must be warned about first (a default `deny` being lifted).
    public func needsWarning(_ bundleID: String, to level: AutopilotAppAccessLevel) -> Bool {
        AutopilotAppAccessDefaults.needsWarning(bundleID: bundleID, to: level, category: Self.category(of: bundleID))
    }

    /// Stores the user's choice. Lifting a default `deny` (after the warning) also lists the app
    /// in `autopilot.deniedAppOverrides`, which the engine requires before it honours the choice.
    public func setAccess(_ bundleID: String, to level: AutopilotAppAccessLevel) {
        guard bundleID != AutopilotAppAccessDefaults.ownBundleID else { return }
        let defaultLevel = AutopilotAppAccessDefaults.level(for: bundleID, category: Self.category(of: bundleID))
        if defaultLevel == .deny {
            if level == .deny {
                resetAccess(bundleID)
            } else {
                access[bundleID] = level
                if !deniedOverrides.contains(bundleID) { deniedOverrides.append(bundleID) }
            }
        } else if level == defaultLevel {
            access.removeValue(forKey: bundleID)
        } else {
            access[bundleID] = level
        }
    }

    public func resetAccess(_ bundleID: String) {
        access.removeValue(forKey: bundleID)
        if deniedOverrides.contains(bundleID) { deniedOverrides.removeAll { $0 == bundleID } }
    }

    static func category(of bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return Bundle(url: url)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
    }

    // MARK: Places

    /// Adds or replaces a place by name (case-insensitive). An empty name or target is ignored.
    public func savePlace(_ place: AutopilotPlace) {
        let name = place.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = place.target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !target.isEmpty else { return }
        let entry = AutopilotPlace(name: name, kind: place.kind, target: target)
        if let index = places.firstIndex(where: { $0.id == entry.id }) { places[index] = entry } else { places.append(entry) }
    }

    public func removePlace(_ place: AutopilotPlace) { places.removeAll { $0.id == place.id } }

    // MARK: Prices

    /// Adds or replaces a model's row; only positive input and output rates are accepted (a free
    /// price would switch the cost budgets off). A new row's cache rates follow from the input
    /// rate; replacing a row keeps what the pane does not edit (cache and long-context rates).
    public func savePrice(_ price: AutopilotModelPrice) {
        let model = price.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, Self.isValidRate(price.inputPerMTok), Self.isValidRate(price.outputPerMTok) else { return }
        var entry = AutopilotModelPrice(model: model, inputPerMTok: price.inputPerMTok, outputPerMTok: price.outputPerMTok)
        if let old = prices.first(where: { $0.model == model }) {
            // A row with nothing but rates derived from its input (one the pane made) re-derives
            // them from the new input. Any other row (a built-in one) keeps the rates the pane
            // does not edit: cache write and read, and the long-context threshold and rates.
            let derived = abs(old.cacheWritePerMTok - old.inputPerMTok * 1.25) < 1e-9
                && abs(old.cacheReadPerMTok - old.inputPerMTok * 0.1) < 1e-9 && old.longContextThreshold == nil
            if !derived {
                entry.cacheWritePerMTok = old.cacheWritePerMTok
                entry.cacheReadPerMTok = old.cacheReadPerMTok
                entry.longContextThreshold = old.longContextThreshold
                entry.longInputPerMTok = old.longInputPerMTok
                entry.longOutputPerMTok = old.longOutputPerMTok
            }
        }
        prices = AutopilotPriceTable(rows: prices).upserting(entry).rows
    }

    public static func isValidRate(_ rate: Double) -> Bool { rate.isFinite && rate > 0 }

    /// Removes a row. A model with no row is charged at the built-in price, never free.
    public func removePrice(_ price: AutopilotModelPrice) { prices.removeAll { $0.id == price.id } }

    public func resetPrices() { prices = AutopilotPriceTable.defaults.rows }
}

// MARK: View

/// Settings > Autopilot (11.1): the first-run text, app access, folders, named places, budgets,
/// the price table, screenshots, the plan card and the logs. Plain system controls, like the other panes.
struct AutopilotSettingsView: View {
    @State var model: AutopilotSettingsModel
    let requestContacts: () -> Void
    let confirmLiftingDeny: (String) async -> Bool
    let chooseFolder: () -> URL?
    let chooseApp: () -> (bundleID: String, name: String)?
    let revealLogs: () -> Void
    var autopilot: any AutopilotControlling = NoAutopilot()
    @State private var folderProblem: String?
    @State private var newPlace = AutopilotPlace(name: "", kind: .folder, target: "")
    @State private var newPriceModel = ""
    @State private var newPriceInput: Double?
    @State private var newPriceOutput: Double?

    var body: some View {
        Form {
            Section(AutopilotDisclosure.title) {
                ForEach(AutopilotDisclosure.paragraphs, id: \.self) { Text($0).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                Toggle("I understand what is sent", isOn: $model.firstRunAcknowledged)
                Toggle("Never send screenshots (switches off reading windows by sight)", isOn: $model.neverSendScreenshots)
            }
            AutonomySections(model: model, grants: GrantsListModel(control: autopilot))
            Section("Plan card") {
                Toggle("Skip the plan card for tasks that only use direct APIs and need no confirmation", isOn: $model.skipPlanCard)
                Toggle("Show a result card on the Island when a task ends", isOn: $model.showDoneCard)
            }
            Section {
                ForEach(model.accessRows) { row in accessRow(row) }
                Button("Add an app…") {
                    if let app = chooseApp() { model.setAccess(app.bundleID, to: model.access[app.bundleID] ?? .read) }
                }
            } header: {
                Text("App access")
            } footer: {
                Text("Deny keeps Autopilot out of an app entirely. Password managers, System Settings and finance apps are denied by default.")
            }
            Section("Folders Autopilot may use") {
                ForEach(model.roots, id: \.self) { path in
                    HStack {
                        Text(AutopilotText.shortPath(AutopilotRoots.resolved([path])[0]))
                        Spacer()
                        Button("Remove") { model.removeRoot(path) }
                    }
                }
                HStack {
                    Button("Add a folder…") {
                        if let url = chooseFolder() { folderProblem = model.addRoot(url) }
                    }
                    Button("Reset to Desktop, Documents, Downloads") { model.resetRoots(); folderProblem = nil }
                }
                if let folderProblem { Text(folderProblem).font(.callout).foregroundStyle(MetricState.warning.color) }
            }
            Section {
                ForEach(model.places) { place in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(place.name)
                            Text("\(place.kind.title): \(place.target)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("Remove") { model.removePlace(place) }
                    }
                }
                HStack {
                    TextField("Name", text: $newPlace.name)
                    Picker("Kind", selection: $newPlace.kind) { ForEach(AutopilotPlace.Kind.allCases, id: \.self) { Text($0.title).tag($0) } }
                        .labelsHidden().frame(width: 130)
                    TextField("Path, address, playlist, bundle ID or email", text: $newPlace.target)
                    Button("Add") { model.savePlace(newPlace); newPlace = AutopilotPlace(name: "", kind: newPlace.kind, target: "") }
                        .disabled(newPlace.name.trimmingCharacters(in: .whitespaces).isEmpty || newPlace.target.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("Named places")
            } footer: {
                Text("Names you use in instructions, such as “project X”, “the team doc”, “my focus playlist” or “my professor”. Autopilot asks the first time it meets an unknown name.")
            }
            Section {
                Toggle("Let Autopilot look up contacts", isOn: Binding(get: { model.contactsEnabled }, set: { on in
                    model.contactsEnabled = on
                    if on { requestContacts() }
                }))
                Toggle("Open drafts in Mail (otherwise they are saved to Drafts)", isOn: $model.openMailDrafts)
            } header: {
                Text("Contacts and Mail")
            } footer: {
                Text("Autopilot never sends email or messages. It prepares drafts and tells you.")
            }
            Section {
                Stepper("Tasks at once: \(model.parallelTasks)", value: $model.parallelTasks, in: AutopilotSettingRanges.parallelTasks)
            } footer: {
                Text("Drops to 1 on low battery, Low Power Mode, heat or memory pressure.")
            }
            Section {
                Stepper("Tool rounds: \(model.toolRounds)", value: $model.toolRounds, in: AutopilotSettingRanges.toolRounds)
                Stepper("Active time: \(model.activeMinutes) min", value: $model.activeMinutes, in: Int(AutopilotSettingRanges.activeSeconds.lowerBound / 60)...Int(AutopilotSettingRanges.activeSeconds.upperBound / 60))
                Stepper("Cost ceiling: \(AutopilotText.cost(model.costCeiling))", value: $model.costCeiling, in: AutopilotSettingRanges.taskUSD, step: 0.05)
                Stepper("Per day across tasks: \(AutopilotText.cost(model.dailyCeiling))", value: $model.dailyCeiling, in: AutopilotSettingRanges.dailyUSD, step: 0.5)
            } header: {
                Text("Budgets per task")
            } footer: {
                Text("Reaching one pauses the task and asks “Continue for 10 more steps?”. Time spent waiting for you does not count.")
            }
            Section {
                ForEach(model.prices) { price in
                    HStack {
                        Text(price.model)
                        Spacer()
                        Text("in \(price.inputPerMTok, format: .number) · out \(price.outputPerMTok, format: .number)").foregroundStyle(.secondary)
                        Button("Remove") { model.removePrice(price) }
                    }
                }
                HStack {
                    TextField("Model", text: $newPriceModel)
                    TextField("Input", value: $newPriceInput, format: .number).frame(width: 70)
                    TextField("Output", value: $newPriceOutput, format: .number).frame(width: 70)
                    Button("Add") {
                        guard let input = newPriceInput, let output = newPriceOutput else { return }
                        model.savePrice(AutopilotModelPrice(model: newPriceModel, inputPerMTok: input, outputPerMTok: output))
                        newPriceModel = ""; newPriceInput = nil; newPriceOutput = nil
                    }
                    .disabled(newPriceModel.trimmingCharacters(in: .whitespaces).isEmpty
                        || !AutopilotSettingsModel.isValidRate(newPriceInput ?? 0) || !AutopilotSettingsModel.isValidRate(newPriceOutput ?? 0))
                }
                Button("Reset to the built-in prices") { model.resetPrices() }
            } header: {
                Text("Price table")
            } footer: {
                Text("US dollars per million tokens. A model with no row is charged at the built-in price.")
            }
            Section("Logs") {
                Stepper("Keep for \(model.logRetentionDays) days", value: $model.logRetentionDays, in: AutopilotSettingRanges.logRetentionDays)
                Stepper("At most \(model.logMaxMegabytes) MB", value: $model.logMaxMegabytes, in: AutopilotSettingRanges.logMaxMegabytes, step: 20)
                Button("Reveal logs", action: revealLogs)
            }
        }
        .formStyle(.grouped)
    }

    private func accessRow(_ row: AutopilotSettingsModel.AccessRow) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(AutopilotText.appName(row.bundleID))
                Text(row.level.explanation).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("Access", selection: Binding(get: { row.level }, set: { level in
                if model.needsWarning(row.bundleID, to: level) {
                    Task { if await confirmLiftingDeny(AutopilotText.appName(row.bundleID)) { model.setAccess(row.bundleID, to: level) } }
                } else {
                    model.setAccess(row.bundleID, to: level)
                }
            })) { ForEach(AutopilotAppAccessLevel.allCases, id: \.self) { Text($0.title).tag($0) } }
                .labelsHidden().frame(width: 120)
            if row.isOverride { Button("Reset") { model.resetAccess(row.bundleID) } }
        }
    }
}
