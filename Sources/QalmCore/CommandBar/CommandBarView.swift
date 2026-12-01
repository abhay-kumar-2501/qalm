import AppKit
import Observation
import SwiftUI

/// Everything the command bar draws. Owned by `CommandBarController`, reset (not rebuilt) on
/// every show; the views only read it and call back through the closures.
@MainActor @Observable final class CommandBarModel {
    /// Sections on screen (suggestions or sectioned results).
    var sections: [CommandSection] = [] {
        didSet { reindex() }
    }
    /// `CommandSectioning.flatten(sections)`: the rows in drawing order.
    private(set) var rows: [CommandItem] = []
    private(set) var indexByID: [String: Int] = [:]
    /// The item drawn as the hero card (`CommandBarLayout.heroItemID`).
    private(set) var heroID: String?
    var selection = 0
    var query = ""
    /// Keys after `⌃⌥ +` on the empty query.
    var footerKeys: [String] = []
    /// ⌘ is held: `⌘n` badges replace the trailing accessories.
    var commandHeld = false
    var detailOpen = false
    /// The selected row's inline control has key focus.
    var controlFocused = false
    /// Live value of the focused slider (the provider's snapshot is not refreshed per step).
    var controlValue: Double?
    /// Live choice of the focused segmented control.
    var choiceIndex: Int?
    /// Action bar toast, cleared after `NativeMotion.toastDuration`.
    var toast: ActionBarStatus?
    /// Bundle paths of running apps, read once per result set (the dot under app icons).
    var runningAppPaths: Set<String> = []
    var targetAppName: String?
    var targetAppIcon: NSImage?
    /// Panel-in content scale (0.985 → 1).
    var entering = false
    let actionPanel = ActionPanelModel()
    /// File facts and text heads already read while this panel is open (re-selecting a file
    /// shows it at once). Emptied on close; at most `previewMemoCapacity` of each.
    private(set) var fileFacts: [URL: CommandFileFacts] = [:]
    private(set) var fileHeads: [URL: String] = [:]
    static let previewMemoCapacity = 24

    func remember(_ facts: CommandFileFacts, for url: URL) {
        if fileFacts.count >= Self.previewMemoCapacity { fileFacts.removeAll() }
        fileFacts[url] = facts
    }

    func remember(head: String, for url: URL) {
        if fileHeads.count >= Self.previewMemoCapacity { fileHeads.removeAll() }
        fileHeads[url] = head
    }

    func forgetPreviews() {
        fileFacts.removeAll()
        fileHeads.removeAll()
    }

    var onRun: ((Int) -> Void)?
    var onSelect: ((Int) -> Void)?
    var onControlValue: ((Double) -> Void)?
    var onChoice: ((Int) -> Void)?

    var queryIsEmpty: Bool { query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var selectedItem: CommandItem? { rows.indices.contains(selection) ? rows[selection] : nil }

    var showsSuggestions: Bool { sections.first?.kind == .suggestions }

    /// The emoji grid replaces the emoji rows for `:` queries.
    var emojiGridActive: Bool {
        CommandBarRules.modeChip(query: query) == "Emoji" && sections.contains { $0.kind == .group(.emoji) }
    }

    /// Flat index range of the emoji section, if any.
    var emojiRange: Range<Int>? {
        var start = 0
        for section in sections {
            if section.kind == .group(.emoji) { return start..<(start + section.items.count) }
            start += section.items.count
        }
        return nil
    }

    var selectionInEmojiGrid: Bool {
        guard emojiGridActive, let range = emojiRange else { return false }
        return range.contains(selection)
    }

    private func reindex() {
        rows = CommandSectioning.flatten(sections)
        var index: [String: Int] = [:]
        for (i, item) in rows.enumerated() where index[item.id] == nil { index[item.id] = i }
        indexByID = index
        heroID = CommandBarLayout.heroItemID(sections)
    }

    // MARK: Action bar

    var actionBarStatus: ActionBarStatus? {
        if let toast { return toast }
        if let status = selectedItem?.status { return ActionBarStatus(status) }
        if queryIsEmpty { return nil }
        let count = rows.count
        return ActionBarStatus(count == 0 ? "No results" : count == 1 ? "1 result" : "\(count) results")
    }

    var showsPrefixStrip: Bool { toast == nil && selectedItem?.status == nil && queryIsEmpty && !footerKeys.isEmpty }

    var actionBarHints: [KeyHint] {
        guard let item = selectedItem else { return [] }
        if item.control != nil { return [KeyHint(keys: ["⇥"], action: controlFocused ? "Done" : "Adjust")] }
        if item.completion != nil { return [KeyHint(keys: ["⇥"], action: "Complete")] }
        return []
    }
}

/// Pure presentation rules of the command bar (spec 3.3–3.10), separate so they are tested.
enum CommandBarRules {
    static let placeholder = "Search apps, files and commands"

    /// The leading glyph for the query and the top result (spec 3.3).
    static func modeGlyph(query: String, top: CommandItem?) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("=") { return "equal" }
        if trimmed.hasPrefix(":") { return "face.smiling" }
        if trimmed.hasPrefix(";") { return "text.quote" }
        if trimmed.hasPrefix("?") { return "line.3.horizontal.decrease" }
        guard let top, !trimmed.isEmpty else { return "magnifyingglass" }
        if top.preview?.answer != nil { return "equal" }
        // An argument command whose keyword the query starts with: the owning feature's symbol.
        if let completion = top.completion?.trimmingCharacters(in: .whitespaces).lowercased(), !completion.isEmpty,
           trimmed.lowercased().hasPrefix(completion), case .symbol(let name) = top.icon {
            return name
        }
        return "magnifyingglass"
    }

    /// The mode chip for a reserved prefix, or nil.
    static func modeChip(query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix(":") { return "Emoji" }
        if trimmed.hasPrefix(";") { return "Snippets" }
        if trimmed.hasPrefix("?") { return "Live query" }
        if trimmed.hasPrefix("=") { return "History" }
        return nil
    }

    /// The remainder of `completion` after the typed `query`, when the query is a strict
    /// (case-insensitive) prefix of it.
    static func completionGhost(query: String, completion: String?) -> String? {
        guard let completion, !query.isEmpty, completion.count > query.count,
              completion.lowercased().hasPrefix(query.lowercased()) else { return nil }
        return String(completion.dropFirst(query.count))
    }

    /// True when running `item` acts on the target app: window commands and paste rows.
    static func actsOnTargetApp(_ item: CommandItem) -> Bool {
        if item.preview?.answer != nil { return true }
        switch item.resolvedGroup {
        case .emoji, .snippets: return true
        case .commands: return item.id.hasPrefix("windows.")
        default: return false
        }
    }

    /// The primary action's name in the action bar.
    static func primaryTitle(_ item: CommandItem) -> String {
        if item.isFallback { return "Ask" }
        if item.preview?.answer != nil { return "Copy" }
        switch item.resolvedGroup {
        case .answers: return "Copy"
        case .apps, .files, .links: return "Open"
        case .emoji, .snippets: return "Paste"
        case .commands: return "Run"
        }
    }

    /// The kind label at the row's trailing edge ("Application", "Script", …).
    static func kindLabel(_ item: CommandItem) -> String {
        if item.resolvedGroup == .links, item.id.hasPrefix("launcher.scripts") { return "Script" }
        return item.resolvedGroup.kindLabel
    }

    /// Character offsets of `title` matched by `query` (semibold in the row).
    static func matchedOffsets(query: String, title: String) -> [Int] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let match = FuzzyMatcher.score(query: trimmed, candidate: title) else { return [] }
        var offsets: [Int] = []
        for range in match.matched {
            let start = title.distance(from: title.startIndex, to: range.lowerBound)
            let length = title.distance(from: range.lowerBound, to: range.upperBound)
            offsets.append(contentsOf: start..<(start + length))
        }
        return offsets
    }

    /// Width of `text` in the field font (where the completion ghost starts).
    @MainActor static func fieldTextWidth(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 22)]).width)
    }

    /// The symbol shown for a secondary action: its info entry, else the title table.
    static func symbol(for item: CommandItem, secondary index: Int) -> String {
        if item.secondaryInfo.indices.contains(index), let symbol = item.secondaryInfo[index].symbol { return symbol }
        return CommandActionInfo.defaultSymbol(forTitle: item.secondary[index].title)
    }

    /// Index of the secondary whose info carries the ⇧↩ shortcut.
    static func shiftReturnSecondary(_ item: CommandItem) -> Int? {
        item.secondaryInfo.indices.first { index in
            index < item.secondary.count && item.secondaryInfo[index].shortcut == ["⇧", "↩"]
        }
    }

    /// The glyph of an emoji row ("🔥  fire" → "🔥").
    static func emojiGlyph(_ item: CommandItem) -> String {
        item.title.components(separatedBy: "  ").first ?? item.title
    }

    static func emojiName(_ item: CommandItem) -> String {
        let parts = item.title.components(separatedBy: "  ")
        return parts.count > 1 ? parts.dropFirst().joined(separator: "  ") : item.title
    }
}

/// The command bar's root view (spec 3.2): field zone, then the body (hero card, sectioned
/// list, detail pane), then the action bar, with the ⌘K panel over the bottom-trailing corner.
/// The AppKit `NSTextField` is passed in; nil (offscreen renders) draws the query as text.
struct CommandBarView: View {
    let model: CommandBarModel
    var field: NSTextField?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            CommandBarFieldView(model: model, field: field)
            if !model.sections.isEmpty {
                Divider()
                HStack(spacing: 0) {
                    CommandBarListView(model: model)
                        .frame(width: model.detailOpen ? CommandBarLayout.listWidth(detailOpen: true) : nil)
                    if model.detailOpen {
                        Divider()
                        CommandBarDetailView(item: model.selectedItem, memo: model)
                            .frame(width: CommandBarLayout.detailWidth)
                            .transition(.opacity)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                Spacer().frame(height: CommandBarLayout.divider)
            } else {
                Spacer(minLength: 0)
            }
            actionBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottomTrailing) {
            if model.actionPanel.isOpen {
                ActionPanelView(model: model.actionPanel)
                    .padding(.trailing, 10)
                    .padding(.bottom, CommandBarLayout.actionBarHeight + 6)
                    .transition(.opacity)
            }
        }
        .scaleEffect(model.entering && !reduceMotion ? NativeMotion.panelInScale : 1, anchor: .top)
        .animation(NativeMotion.resolved(NativeMotion.fade, reduceMotion: reduceMotion), value: model.actionPanel.isOpen)
        .animation(NativeMotion.resolved(NativeMotion.settle, reduceMotion: reduceMotion), value: model.detailOpen)
    }

    private var actionBar: some View {
        let item = model.selectedItem
        return ActionBar(
            status: model.actionBarStatus,
            primary: item.map(CommandBarRules.primaryTitle),
            hints: model.actionBarHints,
            showsActions: item != nil,
            leading: model.showsPrefixStrip ? AnyView(CommandBarPrefixStrip(keys: model.footerKeys)) : nil)
            .animation(NativeMotion.resolved(NativeMotion.fade, reduceMotion: reduceMotion), value: model.toast)
    }
}

/// The empty query's footer line: `⌃⌥ +  Space  A  V  Tab  D …` as shortcut text (spec 2.7).
struct CommandBarPrefixStrip: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 10) {
            Text("⌃⌥ +")
            ForEach(Array(keys.enumerated()), id: \.offset) { Text($0.element) }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold Control and Option, then press " + keys.map(ShortcutText.spoken).joined(separator: ", "))
    }
}

/// A row's leading icon in a 28 pt box.
struct CommandIconView: View {
    let icon: CommandIcon

    var body: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name)
                .font(.title3)
                .foregroundStyle(.secondary)
        case .fileIcon(let url):
            Image(nsImage: IconCache.shared.icon(forFile: url))
                .resizable()
                .aspectRatio(contentMode: .fit)
        case .none:
            Color.clear
        }
    }
}
