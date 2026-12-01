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

/// What the Autopilot pane edits. Every property writes through to the settings store at once;
/// the engine and the tools read the same keys.
@MainActor @Observable public final class AutopilotSettingsModel {
    @ObservationIgnored private let settings: any SettingsStoring

    public var firstRunAcknowledged: Bool { didSet { settings.set(AutopilotSettingKeys.firstRunAcknowledged, firstRunAcknowledged) } }
    public var neverSendScreenshots: Bool { didSet { settings.set(AutopilotSettingKeys.neverSendScreenshots, neverSendScreenshots) } }
    public var skipPlanCard: Bool { didSet { settings.set(AutopilotSettingKeys.skipPlanCard, skipPlanCard) } }
    public var showDoneCard: Bool { didSet { settings.set(AutopilotSettingKeys.showDoneCard, showDoneCard) } }
    public var contactsEnabled: Bool { didSet { settings.set(AutopilotSettingKeys.contactsEnabled, contactsEnabled) } }
    public var openMailDrafts: Bool { didSet { settings.set(AutopilotSettingKeys.openMailDrafts, openMailDrafts) } }
    public var roots: [String] { didSet { settings.set(AutopilotSettingKeys.allowedRoots, roots) } }
    public var access: [String: String] { didSet { settings.set(AutopilotSettingKeys.appAccess, access) } }
    public var places: [PlaceEntry] { didSet { settings.set(AutopilotSettingKeys.places, places) } }
    public var toolRounds: Int { didSet { settings.set(AutopilotSettingKeys.maxToolRounds, toolRounds) } }
    public var activeMinutes: Int { didSet { settings.set(AutopilotSettingKeys.maxActiveMinutes, activeMinutes) } }
    public var costCeiling: Double { didSet { settings.set(AutopilotSettingKeys.costCeilingUSD, costCeiling) } }
    public var dailyCeiling: Double { didSet { settings.set(AutopilotSettingKeys.dailyCeilingUSD, dailyCeiling) } }
    public var prices: [ModelPrice] { didSet { settings.set(AutopilotSettingKeys.priceTable, prices) } }
    public var logRetentionDays: Int { didSet { settings.set(AutopilotSettingKeys.logRetentionDays, logRetentionDays) } }
    public var logMaxMegabytes: Int { didSet { settings.set(AutopilotSettingKeys.logMaxMegabytes, logMaxMegabytes) } }

    public init(settings: any SettingsStoring) {
        self.settings = settings
        firstRunAcknowledged = settings.get(AutopilotSettingKeys.firstRunAcknowledged)
        neverSendScreenshots = settings.get(AutopilotSettingKeys.neverSendScreenshots)
        skipPlanCard = settings.get(AutopilotSettingKeys.skipPlanCard)
        showDoneCard = settings.get(AutopilotSettingKeys.showDoneCard)
        contactsEnabled = settings.get(AutopilotSettingKeys.contactsEnabled)
        openMailDrafts = settings.get(AutopilotSettingKeys.openMailDrafts)
        roots = settings.get(AutopilotSettingKeys.allowedRoots)
        access = settings.get(AutopilotSettingKeys.appAccess)
        places = settings.get(AutopilotSettingKeys.places)
        toolRounds = settings.get(AutopilotSettingKeys.maxToolRounds)
        activeMinutes = settings.get(AutopilotSettingKeys.maxActiveMinutes)
        costCeiling = settings.get(AutopilotSettingKeys.costCeilingUSD)
        dailyCeiling = settings.get(AutopilotSettingKeys.dailyCeilingUSD)
        prices = settings.get(AutopilotSettingKeys.priceTable)
        logRetentionDays = settings.get(AutopilotSettingKeys.logRetentionDays)
        logMaxMegabytes = settings.get(AutopilotSettingKeys.logMaxMegabytes)
    }

    // MARK: Folders

    /// Adds a folder; the answer is why not, in words, or nil when it was added.
    @discardableResult
    public func addRoot(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        if let problem = AllowedFolderRules.problem(for: url, home: home) { return problem }
        let path = url.standardizedFileURL.path
        if !roots.contains(path) { roots.append(path) }
        return nil
    }

    public func removeRoot(_ path: String) { roots.removeAll { $0 == path } }
    public func resetRoots() { roots = AutopilotSettingKeys.defaultRoots }

    // MARK: App access

    public struct AccessRow: Identifiable, Equatable, Sendable {
        public var bundleID: String
        public var level: AppAccessLevel
        public var isOverride: Bool
        public var defaultLevel: AppAccessLevel?
        public var id: String { bundleID }
    }

    /// The defaults, plus every app the user set explicitly, by name.
    public var accessRows: [AccessRow] {
        let known = Set(AppAccessDefaults.act + AppAccessDefaults.launch + AppAccessDefaults.deny).union(access.keys)
        return known.sorted().compactMap { bundleID in
            let defaultLevel = AppAccessDefaults.level(for: bundleID, category: Self.category(of: bundleID))
            guard let level = AppAccessDefaults.effective(bundleID, overrides: access, category: Self.category(of: bundleID)) else { return nil }
            return AccessRow(bundleID: bundleID, level: level, isOverride: access[bundleID] != nil, defaultLevel: defaultLevel)
        }
    }

    /// Whether moving `bundleID` to `level` must be warned about first (a default `deny` being lifted).
    public func needsWarning(_ bundleID: String, to level: AppAccessLevel) -> Bool {
        AppAccessDefaults.needsWarning(bundleID: bundleID, to: level, category: Self.category(of: bundleID))
    }

    public func setAccess(_ bundleID: String, to level: AppAccessLevel) {
        if level == AppAccessDefaults.level(for: bundleID, category: Self.category(of: bundleID)) {
            access.removeValue(forKey: bundleID)
        } else {
            access[bundleID] = level.rawValue
        }
    }

    public func resetAccess(_ bundleID: String) { access.removeValue(forKey: bundleID) }

    static func category(of bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return Bundle(url: url)?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
    }

    // MARK: Places

    /// Adds or replaces a place by name (case-insensitive). An empty name or target is ignored.
    public func savePlace(_ place: PlaceEntry) {
        let name = place.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = place.target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !target.isEmpty else { return }
        let entry = PlaceEntry(name: name, kind: place.kind, target: target)
        if let index = places.firstIndex(where: { $0.id == entry.id }) { places[index] = entry } else { places.append(entry) }
    }

    public func removePlace(_ place: PlaceEntry) { places.removeAll { $0.id == place.id } }

    // MARK: Prices

    public func savePrice(_ price: ModelPrice) {
        let model = price.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, price.inputPerMTok >= 0, price.outputPerMTok >= 0 else { return }
        let entry = ModelPrice(model: model, inputPerMTok: price.inputPerMTok, outputPerMTok: price.outputPerMTok)
        if let index = prices.firstIndex(where: { $0.id == entry.id }) { prices[index] = entry } else { prices.append(entry) }
    }

    public func removePrice(_ price: ModelPrice) { prices.removeAll { $0.id == price.id } }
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
    @State private var folderProblem: String?
    @State private var newPlace = PlaceEntry(name: "", kind: .folder, target: "")
    @State private var newPrice = ModelPrice(model: "", inputPerMTok: 0, outputPerMTok: 0)

    var body: some View {
        Form {
            Section(AutopilotDisclosure.title) {
                ForEach(AutopilotDisclosure.paragraphs, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                Toggle("I understand what is sent", isOn: $model.firstRunAcknowledged)
                Toggle("Never send screenshots (switches off reading windows by sight)", isOn: $model.neverSendScreenshots)
            }
            Section("Plan card") {
                Toggle("Skip the plan card for tasks that only use direct APIs and need no confirmation", isOn: $model.skipPlanCard)
                Toggle("Show a result card on the Island when a task ends", isOn: $model.showDoneCard)
            }
            Section("App access") {
                Text("Deny keeps Autopilot out of an app entirely. Password managers, System Settings and finance apps are denied by default.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(model.accessRows) { row in accessRow(row) }
                Button("Add an app…") {
                    if let app = chooseApp() { model.setAccess(app.bundleID, to: model.access[app.bundleID].flatMap(AppAccessLevel.init(rawValue:)) ?? .read) }
                }
            }
            Section("Folders Autopilot may use") {
                ForEach(model.roots, id: \.self) { path in
                    HStack {
                        Text(AutopilotText.shortPath(URL(fileURLWithPath: path)))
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
                if let folderProblem { Text(folderProblem).font(.callout).foregroundStyle(HUDColor.warning) }
            }
            Section("Named places") {
                Text("Names you use in instructions, such as “project X”, “the team doc”, “my focus playlist” or “my professor”. Autopilot asks the first time it meets an unknown name.")
                    .font(.callout).foregroundStyle(.secondary)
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
                    Picker("Kind", selection: $newPlace.kind) { ForEach(PlaceEntry.Kind.allCases, id: \.self) { Text($0.title).tag($0) } }
                        .labelsHidden().frame(width: 130)
                    TextField("Path, address, playlist, bundle ID or email", text: $newPlace.target)
                    Button("Add") { model.savePlace(newPlace); newPlace = PlaceEntry(name: "", kind: newPlace.kind, target: "") }
                        .disabled(newPlace.name.trimmingCharacters(in: .whitespaces).isEmpty || newPlace.target.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section("Contacts and Mail") {
                Toggle("Let Autopilot look up contacts", isOn: Binding(get: { model.contactsEnabled }, set: { on in
                    model.contactsEnabled = on
                    if on { requestContacts() }
                }))
                Toggle("Open drafts in Mail (otherwise they are saved to Drafts)", isOn: $model.openMailDrafts)
                Text("Autopilot never sends email or messages. It prepares drafts and tells you.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Budgets per task") {
                Stepper("Tool rounds: \(model.toolRounds)", value: $model.toolRounds, in: AutopilotSettingKeys.toolRoundsRange)
                Stepper("Active time: \(model.activeMinutes) min", value: $model.activeMinutes, in: AutopilotSettingKeys.activeMinutesRange)
                Stepper("Cost ceiling: \(AutopilotText.cost(model.costCeiling))", value: $model.costCeiling, in: AutopilotSettingKeys.costRange, step: 0.05)
                Stepper("Per day across tasks: \(AutopilotText.cost(model.dailyCeiling))", value: $model.dailyCeiling, in: AutopilotSettingKeys.dailyRange, step: 0.5)
                Text("Reaching one pauses the task and asks “Continue for 10 more steps?”. Time spent waiting for you does not count.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Price table") {
                Text("US dollars per million tokens. Leave it empty to use the built-in table.").font(.callout).foregroundStyle(.secondary)
                ForEach(model.prices) { price in
                    HStack {
                        Text(price.model)
                        Spacer()
                        Text("in \(price.inputPerMTok, format: .number) · out \(price.outputPerMTok, format: .number)").foregroundStyle(.secondary)
                        Button("Remove") { model.removePrice(price) }
                    }
                }
                HStack {
                    TextField("Model", text: $newPrice.model)
                    TextField("Input", value: $newPrice.inputPerMTok, format: .number).frame(width: 70)
                    TextField("Output", value: $newPrice.outputPerMTok, format: .number).frame(width: 70)
                    Button("Add") { model.savePrice(newPrice); newPrice = ModelPrice(model: "", inputPerMTok: 0, outputPerMTok: 0) }
                        .disabled(newPrice.model.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section("Logs") {
                Stepper("Keep for \(model.logRetentionDays) days", value: $model.logRetentionDays, in: 1...90)
                Stepper("At most \(model.logMaxMegabytes) MB", value: $model.logMaxMegabytes, in: 20...1000, step: 20)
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
            })) { ForEach(AppAccessLevel.allCases, id: \.self) { Text($0.title).tag($0) } }
                .labelsHidden().frame(width: 120)
            if row.isOverride { Button("Reset") { model.resetAccess(row.bundleID) } }
        }
    }
}
