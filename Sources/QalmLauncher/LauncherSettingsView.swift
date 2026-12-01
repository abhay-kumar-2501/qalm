import AppKit
import QalmCore
import SwiftUI

/// Settings > Launcher, in HUD style: script folders and refused scripts, quicklinks, emoji
/// recents, calculator history and live queries.
struct LauncherSettingsView: View {
    let store: LiveQueryStore
    let windows: LiveQueryWindows
    let settings: any SettingsStoring
    let catalog: ScriptCatalog
    let scriptsFolder: URL
    let history: CalcHistoryStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: HUDMetrics.grid * 2) {
                HUDHeader(title: "Launcher")
                ScriptSettingsSection(settings: settings, catalog: catalog, scriptsFolder: scriptsFolder)
                QuicklinkSettingsSection(settings: settings)
                ExtrasSettingsSection(settings: settings, history: history)
                LiveQuerySettingsSection(store: store, windows: windows)
            }
            .padding(HUDMetrics.cardPadding)
        }
        .background(HUDColor.panel)
    }
}

// MARK: Building blocks

/// A titled card: label-style heading, then the content on a `raised` card.
private struct HUDSection<Content: View>: View {
    let title: String
    var caption: String?
    @ViewBuilder let content: () -> Content
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        VStack(alignment: .leading, spacing: HUDMetrics.grid) {
            Text(HUDFormat.label(title))
                .font(HUDFont.label)
                .tracking(HUDFont.labelTracking)
                .foregroundStyle(HUDColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if let caption {
                Text(caption)
                    .font(HUDFont.micro)
                    .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: HUDMetrics.grid) { content() }
                .padding(HUDMetrics.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(HUDColor.raised, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
                    .strokeBorder(HUDColor.line(rendering.accessibility), lineWidth: HUDMetrics.hairline))
        }
    }
}

private struct HUDNote: View {
    let text: String
    var tint: HUDTint?
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        Text(text)
            .font(HUDFont.micro)
            .foregroundStyle(tint?.color ?? HUDColor.secondaryText(rendering.accessibility))
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct HUDDivider: View {
    @Environment(\.hudRendering) private var rendering
    var body: some View {
        Rectangle().fill(HUDColor.divider(rendering.accessibility)).frame(height: HUDMetrics.hairline)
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
        HUDSection(title: "Script commands",
                   caption: "Executable files you own, not writable by group or others. Tags such as @qalm.title, @qalm.mode and @qalm.argument1 (or their @raycast. forms) go in comments in the first 30 lines.") {
            folderRow(scriptsFolder.path, removable: false)
            ForEach(folders, id: \.self) { folderRow($0, removable: true) }
            HStack(spacing: HUDMetrics.grid) {
                Button("Add Folder…") { addFolder() }.buttonStyle(.hudSecondary)
                Button("Rescan") { reload(force: true) }.buttonStyle(.hudSecondary)
                Spacer()
                HUDChip("\(runnableCount) ready", tint: .accent)
            }
            if !refused.isEmpty {
                HUDDivider()
                HUDNote(text: "Refused", tint: .caution)
                ForEach(refused) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: HUDMetrics.grid) {
                        HUDChip("Refused", state: .caution)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.url.lastPathComponent)
                                .font(HUDFont.body)
                                .foregroundStyle(HUDColor.textPrimary)
                            HUDNote(text: entry.refusal?.reason ?? "")
                        }
                    }
                }
            }
        }
        .onAppear { reload(force: true) }
    }

    private func folderRow(_ path: String, removable: Bool) -> some View {
        HStack(spacing: HUDMetrics.grid) {
            Text((path as NSString).abbreviatingWithTildeInPath)
                .font(HUDFont.body)
                .foregroundStyle(HUDColor.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("Reveal") { reveal(path, create: !removable) }.buttonStyle(.hudSecondary)
            if removable {
                Button("Remove") {
                    settings.set(.launcherScriptFolders, settings.get(.launcherScriptFolders).filter { $0 != path })
                    reload(force: true)
                }
                .buttonStyle(.hudSecondary)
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
        HUDSection(title: "Quicklinks",
                   caption: "Type the keyword and your text in the command bar, for example gh swift testing. {query} is everything after the keyword, {1}, {2} single words. http, https and other schemes you type are allowed; file:, javascript: and data: are refused. Nothing is requested until you press Return.") {
            ForEach($links) { $link in
                QuicklinkEditor(link: $link, onDelete: { delete(link.id) })
                    .onChange(of: link) { _, _ in save() }
                HUDDivider()
            }
            Button("Add Quicklink") {
                links.append(Quicklink(name: "New quicklink", keyword: "", urlTemplate: "https://", enabled: false))
                save()
            }
            .buttonStyle(.hudPrimary)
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
        VStack(alignment: .leading, spacing: HUDMetrics.grid) {
            HStack(spacing: HUDMetrics.grid) {
                Toggle(isOn: $link.enabled) { Text(link.name.isEmpty ? "Quicklink" : link.name) }
                    .toggleStyle(.hud)
                Button("Delete", action: onDelete).buttonStyle(.hudSecondary)
            }
            HStack(spacing: HUDMetrics.grid) {
                TextField("Name", text: $link.name).textFieldStyle(.hud)
                TextField("Keyword", text: $link.keyword).textFieldStyle(.hud).frame(maxWidth: 120)
            }
            TextField("URL template, e.g. https://example.com/search?q={query}", text: $link.urlTemplate)
                .textFieldStyle(.hud)
            TextField("Open with app (bundle ID, optional)", text: Binding(
                get: { link.appBundleID ?? "" },
                set: { link.appBundleID = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }))
                .textFieldStyle(.hud)
            if let problem { HUDNote(text: problem, tint: .warning) }
        }
    }
}

// MARK: Emoji and calculator

private struct ExtrasSettingsSection: View {
    let settings: any SettingsStoring
    let history: CalcHistoryStore
    @State private var recentCount = 0
    @State private var historyCount = 0

    var body: some View {
        HUDSection(title: "Emoji and calculator",
                   caption: "Type : and a word for emoji and symbols (Return pastes, ⌘Return copies). Type = alone for the calculator history; ans in an expression is the last result.") {
            HStack(spacing: HUDMetrics.grid) {
                Text("Emoji recents").font(HUDFont.body).foregroundStyle(HUDColor.textPrimary)
                HUDChip("\(recentCount)/\(Recents.emojiCap)")
                Spacer()
                Button("Clear") {
                    settings.set(.launcherEmojiRecents, [])
                    reload()
                }
                .buttonStyle(.hudSecondary)
                .disabled(recentCount == 0)
            }
            HStack(spacing: HUDMetrics.grid) {
                Text("Calculator history").font(HUDFont.body).foregroundStyle(HUDColor.textPrimary)
                HUDChip("\(historyCount)/\(CalcHistory.cap)")
                Spacer()
                Button("Clear History") {
                    history.clear()
                    reload()
                }
                .buttonStyle(.hudSecondary)
                .disabled(historyCount == 0)
            }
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
        HUDSection(title: "Live queries") {
            if store.queries.isEmpty {
                HUDNote(text: "None yet. Type ? and a filter in the command bar (for example ? kind:pdf modified:7d), then choose Save as Live Query.")
            }
            ForEach(store.queries) { query in
                LiveQueryRow(query: query, store: store, windows: windows)
                HUDDivider()
            }
            if let error = store.lastError {
                HUDNote(text: error, tint: .warning)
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
        VStack(alignment: .leading, spacing: HUDMetrics.grid) {
            HStack(spacing: HUDMetrics.grid) {
                TextField("Name", text: $name)
                    .textFieldStyle(.hud)
                    .onSubmit { if canSave { commit() } }
                Button(expanded ? "Less" : "Edit") { expanded.toggle() }.buttonStyle(.hudSecondary)
            }
            if expanded {
                TextField("Predicate", text: $predicate, axis: .vertical)
                    .textFieldStyle(.hud)
                if !predicateIsValid {
                    HUDNote(text: "Not a valid Spotlight predicate.", tint: .warning)
                }
                TextField("Folders (comma separated, empty = home)", text: $scopes)
                    .textFieldStyle(.hud)
                HStack(spacing: HUDMetrics.grid) {
                    Button("Save") { commit() }.buttonStyle(.hudPrimary).disabled(!canSave)
                    Button("Delete") {
                        windows.close(query.id)
                        store.delete(id: query.id)
                    }
                    .buttonStyle(.hudSecondary)
                }
            }
        }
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
