import AppKit
import QalmCore
import SwiftUI

/// Settings > Launcher: command bar behaviour (preview pane, Esc, currency, suggestions),
/// script folders and refused scripts, quicklinks, emoji recents, calculator history and live
/// queries.
struct LauncherSettingsView: View {
    let store: LiveQueryStore
    let windows: LiveQueryWindows
    let settings: any SettingsStoring
    let catalog: ScriptCatalog
    let scriptsFolder: URL
    let history: CalcHistoryStore

    var body: some View {
        Form {
            CommandBarSettingsSection(settings: settings)
            ScriptSettingsSection(settings: settings, catalog: catalog, scriptsFolder: scriptsFolder)
            QuicklinkSettingsSection(settings: settings)
            ExtrasSettingsSection(settings: settings, history: history)
            LiveQuerySettingsSection(store: store, windows: windows)
        }
        .formStyle(.grouped)
    }
}

// MARK: Building blocks

private struct Note: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Command bar

struct CommandBarSettingsSection: View {
    let settings: any SettingsStoring
    @State private var detailPane: CommandDetailPaneMode = .auto
    @State private var escClearsFirst = true
    @State private var currency = false
    @State private var pinnedText = ""
    @State private var pinnedProblem: String?
    @State private var suggestionCount = 0

    var body: some View {
        Section {
            Picker("Preview pane", selection: $detailPane) {
                ForEach(CommandDetailPaneMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .onChange(of: detailPane) { _, value in settings.set(.launcherDetailPane, value) }
            Toggle("Esc clears the field before closing", isOn: $escClearsFirst)
                .onChange(of: escClearsFirst) { _, value in settings.set(.launcherEscClearsFirst, value) }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Currency conversion", isOn: $currency)
                    .onChange(of: currency) { _, value in settings.set(.launcherCurrencyEnabled, value) }
                Note(text: "Fetches daily reference rates from the European Central Bank when you convert. Your query is not sent.")
            }
            VStack(alignment: .leading, spacing: 4) {
                TextField("Currencies to show", text: $pinnedText, prompt: Text("USD, EUR, GBP"))
                    .onSubmit { savePinned() }
                    .disabled(!currency)
                if let pinnedProblem { Note(text: pinnedProblem, tint: .red) }
                else { Note(text: "Offered as Copy as … in the action panel. Press Return to save.") }
            }
            LabeledContent("Suggestions") {
                HStack(spacing: 8) {
                    TagLabel("\(suggestionCount) remembered")
                    Button("Reset suggestions") {
                        SettingsCommandUsageStore(settings: settings).reset()
                        suggestionCount = 0
                    }
                    .disabled(suggestionCount == 0)
                }
            }
        } header: {
            Text("Command bar")
        } footer: {
            Text("The preview pane shows the selected file, app, script or quicklink; ⌘Y toggles it. Suggestions are the commands you run most, shown when the field is empty.")
        }
        .onAppear(perform: reload)
    }

    private func reload() {
        detailPane = settings.get(.launcherDetailPane)
        escClearsFirst = settings.get(.launcherEscClearsFirst)
        currency = settings.get(.launcherCurrencyEnabled)
        pinnedText = settings.get(.launcherCurrencyPinned).joined(separator: ", ")
        suggestionCount = settings.get(.launcherUsage).count
    }

    private func savePinned() {
        switch Self.parsePinned(pinnedText) {
        case .success(let codes):
            pinnedProblem = nil
            settings.set(.launcherCurrencyPinned, codes)
            pinnedText = codes.joined(separator: ", ")
        case .failure(let error):
            pinnedProblem = error.message
        }
    }

    struct PinnedError: Error, Equatable {
        var message: String
    }

    /// "usd eur, gbp" → ["USD", "EUR", "GBP"]; unknown codes are an error. Pure.
    static func parsePinned(_ text: String) -> Result<[String], PinnedError> {
        var codes: [String] = []
        var unknown: [String] = []
        for word in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            let code = word.uppercased()
            if CurrencyCatalog.names[code] == nil { unknown.append(String(word)) }
            else if !codes.contains(code) { codes.append(code) }
        }
        if !unknown.isEmpty {
            return .failure(PinnedError(message: "Not an ECB currency: " + unknown.joined(separator: ", ")))
        }
        return .success(codes)
    }
}

// MARK: Scripts

private struct ScriptSettingsSection: View {
    let settings: any SettingsStoring
    let catalog: ScriptCatalog
    let scriptsFolder: URL
    @State private var folders: [String] = []
    @State private var refused: [ScriptEntry] = []
    @State private var runnableCount = 0

    var body: some View {
        Section {
            folderRow(scriptsFolder.path, removable: false)
            ForEach(folders, id: \.self) { folderRow($0, removable: true) }
            HStack(spacing: 8) {
                Button("Add folder…") { addFolder() }
                Button("Rescan") { reload(force: true) }
                Spacer()
                TagLabel("\(runnableCount) ready", tint: .accent)
            }
        } header: {
            Text("Script commands")
        } footer: {
            Text("Executable files you own, not writable by group or others. Tags such as @qalm.title, @qalm.mode and @qalm.argument1 (or their @raycast. forms) go in comments in the first 30 lines.")
        }
        .onAppear { reload(force: true) }
        if !refused.isEmpty {
            Section("Refused scripts") {
                ForEach(refused) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        StatusBadge("Refused", state: .caution)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.url.lastPathComponent)
                            Note(text: entry.refusal?.reason ?? "")
                        }
                    }
                }
            }
        }
    }

    private func folderRow(_ path: String, removable: Bool) -> some View {
        HStack(spacing: 8) {
            Text((path as NSString).abbreviatingWithTildeInPath)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("Reveal") { reveal(path, create: !removable) }
            if removable {
                Button("Remove") {
                    settings.set(.launcherScriptFolders, settings.get(.launcherScriptFolders).filter { $0 != path })
                    reload(force: true)
                }
            }
        }
    }

    private func reload(force: Bool) {
        if force { catalog.invalidate() }
        catalog.refreshIfNeeded()
        folders = settings.get(.launcherScriptFolders)
        refused = catalog.refused
        runnableCount = catalog.runnable.count
    }

    private func reveal(_ path: String, create: Bool) {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        if create { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = (url.path as NSString).abbreviatingWithTildeInPath
        var current = settings.get(.launcherScriptFolders)
        guard !current.contains(path), !current.contains(url.path) else { return }
        current.append(path)
        settings.set(.launcherScriptFolders, current)
        reload(force: true)
    }
}

// MARK: Quicklinks

private struct QuicklinkSettingsSection: View {
    let settings: any SettingsStoring
    @State private var links: [Quicklink] = []

    var body: some View {
        Section {
            ForEach($links) { $link in
                QuicklinkEditor(link: $link, onDelete: { delete(link.id) })
                    .onChange(of: link) { _, _ in save() }
            }
            Button("Add quicklink") {
                links.append(Quicklink(name: "New quicklink", keyword: "", urlTemplate: "https://", enabled: false))
                save()
            }
        } header: {
            Text("Quicklinks")
        } footer: {
            Text("Type the keyword and your text in the command bar, for example gh swift testing. {query} is everything after the keyword, {1}, {2} single words. http, https and other schemes you type are allowed; file:, javascript: and data: are refused. Nothing is requested until you press Return.")
        }
        .onAppear { links = settings.get(.launcherQuicklinks) }
    }

    private func delete(_ id: UUID) {
        links.removeAll { $0.id == id }
        save()
    }

    private func save() { settings.set(.launcherQuicklinks, links) }
}

private struct QuicklinkEditor: View {
    @Binding var link: Quicklink
    let onDelete: () -> Void

    private var problem: String? {
        if link.keyword.contains(where: \.isWhitespace) { return "The keyword must be one word." }
        return QuicklinkTemplate.validate(template: link.urlTemplate)?.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Toggle(isOn: $link.enabled) { Text(link.name.isEmpty ? "Quicklink" : link.name) }
                Button("Delete", action: onDelete)
            }
            HStack(spacing: 8) {
                TextField("Name", text: $link.name)
                TextField("Keyword", text: $link.keyword).frame(maxWidth: 120)
            }
            TextField("URL template, e.g. https://example.com/search?q={query}", text: $link.urlTemplate)
            HStack(spacing: 8) {
                Text("Open with").foregroundStyle(.secondary)
                Text(link.appBundleID.map { AppNames.name(for: $0) } ?? "Your default browser")
                Spacer()
                Button(link.appBundleID == nil ? "Choose App…" : "Change…") {
                    if let id = AppNames.pick(adding: [], prompt: "Choose", allowsMultiple: false).first { link.appBundleID = id }
                }
                if link.appBundleID != nil {
                    Button("Use Default") { link.appBundleID = nil }
                }
            }
            if let problem { Note(text: problem, tint: .red) }
        }
        .padding(.vertical, 4)
    }
}

// MARK: Emoji and calculator

private struct ExtrasSettingsSection: View {
    let settings: any SettingsStoring
    let history: CalcHistoryStore
    @State private var recentCount = 0
    @State private var historyCount = 0

    var body: some View {
        Section {
            LabeledContent("Emoji recents") {
                HStack(spacing: 8) {
                    TagLabel("\(recentCount)/\(Recents.emojiCap)")
                    Button("Clear") {
                        settings.set(.launcherEmojiRecents, [])
                        reload()
                    }
                    .disabled(recentCount == 0)
                }
            }
            LabeledContent("Calculator history") {
                HStack(spacing: 8) {
                    TagLabel("\(historyCount)/\(CalcHistory.cap)")
                    Button("Clear history") {
                        history.clear()
                        reload()
                    }
                    .disabled(historyCount == 0)
                }
            }
        } header: {
            Text("Emoji and calculator")
        } footer: {
            Text("Type : and a word for emoji and symbols (Return pastes, ⌘Return copies). Type = alone for the calculator history; ans in an expression is the last result.")
        }
        .onAppear { reload() }
    }

    private func reload() {
        recentCount = settings.get(.launcherEmojiRecents).count
        historyCount = history.entries.count
    }
}

// MARK: Live queries

private struct LiveQuerySettingsSection: View {
    let store: LiveQueryStore
    let windows: LiveQueryWindows

    var body: some View {
        Section("Live queries") {
            if store.queries.isEmpty {
                Note(text: "None yet. Type ? and a filter in the command bar (for example ? kind:pdf modified:7d), then choose Save as live query.")
            }
            ForEach(store.queries) { query in
                LiveQueryRow(query: query, store: store, windows: windows)
            }
            if let error = store.lastError {
                Note(text: error, tint: .red)
            }
        }
    }
}

private struct LiveQueryRow: View {
    let query: LiveQuery
    let store: LiveQueryStore
    let windows: LiveQueryWindows

    @State private var name: String
    @State private var predicate: String
    @State private var scopes: String
    @State private var expanded = false

    init(query: LiveQuery, store: LiveQueryStore, windows: LiveQueryWindows) {
        self.query = query
        self.store = store
        self.windows = windows
        _name = State(initialValue: query.name)
        _predicate = State(initialValue: query.predicate)
        _scopes = State(initialValue: query.scopes.map(\.path).joined(separator: ", "))
    }

    private var predicateIsValid: Bool { FileSearch.metadataPredicate(from: predicate) != nil }
    private var parsedScopes: [URL] {
        scopes.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
    }
    private var canSave: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && predicateIsValid }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Name", text: $name)
                    .onSubmit { if canSave { commit() } }
                Button(expanded ? "Less" : "Edit") { expanded.toggle() }
            }
            if expanded {
                TextField("Search rule", text: $predicate, axis: .vertical)
                if !predicateIsValid {
                    Note(text: "Not a valid search rule.", tint: .red)
                }
                TextField("Folders (comma separated, empty = home)", text: $scopes)
                HStack(spacing: 8) {
                    Button("Save") { commit() }.buttonStyle(.borderedProminent).disabled(!canSave)
                    Button("Delete") {
                        windows.close(query.id)
                        store.delete(id: query.id)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func commit() {
        var updated = query
        updated.name = name.trimmingCharacters(in: .whitespaces)
        updated.predicate = predicate
        updated.scopes = parsedScopes
        if updated != query { windows.close(query.id) }
        store.update(updated)
    }
}
