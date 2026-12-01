import AppKit
import ImageIO
import QalmCore
import Observation
import SwiftUI

enum PanelKey { case up, down, paste, pastePlain, copyOnly, togglePin, delete }

/// The panel window. Keys that need modifiers are handled here, before the search field sees them.
/// This sees only keys sent to this panel while it is key; it is not a global monitor.
@MainActor final class ClipboardPanel: FloatingPanel {
    var onKey: ((PanelKey) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !((firstResponder as? NSTextView)?.hasMarkedText() ?? false),
           let key = Self.key(for: event) {
            onKey?(key)
            return
        }
        super.sendEvent(event)
    }

    private static func key(for event: NSEvent) -> PanelKey? {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch event.keyCode {
        case UInt16(KeyCode.upArrow) where flags.isEmpty: return .up
        case UInt16(KeyCode.downArrow) where flags.isEmpty: return .down
        case UInt16(KeyCode.returnKey), 76:
            if flags == .command { return .copyOnly }
            if flags == .shift { return .pastePlain }
            return flags.isEmpty ? .paste : nil
        case UInt16(KeyCode.p) where flags == .command: return .togglePin
        case UInt16(KeyCode.delete) where flags == .command: return .delete
        default: return nil
        }
    }
}

@MainActor @Observable final class ClipboardPanelModel {
    let store: ClipboardStore
    var query = "" { didSet { if query != oldValue { refresh() } } }
    private(set) var rows: [ClipboardItem] = []
    var selectedID: UUID?
    var status: String?

    @ObservationIgnored var onChoose: ((ClipboardItem, PanelKey) -> Void)?

    init(store: ClipboardStore) {
        self.store = store
        refresh()
    }

    func refresh() {
        rows = ClipboardSearch.rank(store.items, query: query)
        if let selectedID, rows.contains(where: { $0.id == selectedID }) { return }
        selectedID = rows.first?.id
    }

    var selectedItem: ClipboardItem? { rows.first { $0.id == selectedID } }

    func move(_ delta: Int) {
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex { $0.id == selectedID } ?? 0
        selectedID = rows[min(max(current + delta, 0), rows.count - 1)].id
    }

    func handle(_ key: PanelKey) {
        switch key {
        case .up: move(-1)
        case .down: move(1)
        case .paste, .pastePlain, .copyOnly:
            if let item = selectedItem { onChoose?(item, key) }
        case .togglePin:
            guard let item = selectedItem else { return }
            if !store.setPinned(id: item.id, !item.isPinned) {
                status = "You can pin up to \(store.limits.maxPinned) items."
            }
            refresh()
        case .delete:
            guard let item = selectedItem else { return }
            let index = rows.firstIndex { $0.id == item.id } ?? 0
            store.delete(id: item.id)
            refresh()
            if !rows.isEmpty { selectedID = rows[min(index, rows.count - 1)].id }
        }
    }

    func clearHistory() {
        store.clearUnpinned()
        refresh()
    }
}

/// What the panel's header and footer say, kept out of the view so tests can read it.
enum ClipboardPanelText {
    static let keyHints: [KeyHint] = [
        KeyHint(keys: ["↩"], action: "Paste"),
        KeyHint(keys: ["⇧", "↩"], action: "Plain"),
        KeyHint(keys: ["⌘", "↩"], action: "Copy"),
        KeyHint(keys: ["⌘", "P"], action: "Pin"),
        KeyHint(keys: ["⌘", "⌫"], action: "Delete"),
    ]

    static func caption(items: Int) -> String { items == 1 ? "1 item" : "\(items) items" }

    /// The footer's left side: a status message wins over the counts.
    static func context(status: String?, items: Int, pinned: Int) -> String {
        if let status { return status }
        return "\(items) kept · \(pinned) pinned"
    }
}

/// The history panel: a `NativePanel` with a search field, selectable rows and the key hints in
/// the footer.
struct ClipboardPanelView: View {
    @Bindable var model: ClipboardPanelModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        NativePanel(title: "Clipboard", captions: [ClipboardPanelText.caption(items: model.store.items.count)],
                    footer: PanelFooter(context: ClipboardPanelText.context(status: model.status,
                                                                            items: model.store.items.count,
                                                                            pinned: model.store.pinnedCount),
                                        keyHints: ClipboardPanelText.keyHints)) {
            VStack(spacing: 0) {
                searchBar
                list
            }
        }
        .frame(width: 580, height: 440)
        .onAppear { searchFocused = true }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search clipboard history", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
            if model.store.unpinnedCount > 0 {
                Button("Clear history") { model.clearHistory() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, NativeMetrics.padding)
        .padding(.vertical, 8)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, item in
                        if let title = sectionTitle(at: index) {
                            Text(title)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.top, 8)
                                .padding(.bottom, 2)
                                .accessibilityAddTraits(.isHeader)
                        }
                        ClipboardRow(item: item, store: model.store, selected: item.id == model.selectedID)
                            .id(item.id)
                            .onTapGesture {
                                model.selectedID = item.id
                                model.onChoose?(item, .paste)
                            }
                    }
                    if model.rows.isEmpty {
                        Text(model.query.isEmpty ? "Nothing copied yet." : "No matches.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    }
                }
                .padding(.vertical, 4)
            }
            .onChange(of: model.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func sectionTitle(at index: Int) -> String? {
        let rows = model.rows
        let pinned = rows[index].isPinned
        if index == 0 { return pinned ? "Pinned" : nil }
        let previous = rows[index - 1].isPinned
        return (previous && !pinned) ? "Recent" : nil
    }
}

private struct ClipboardRow: View {
    let item: ClipboardItem
    let store: ClipboardStore
    let selected: Bool
    @State private var thumbnail: NSImage?

    private static let formatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    var body: some View {
        HStack(spacing: 10) {
            leading
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(titleText)
                    .lineLimit(2)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if item.isPinned { TagLabel("Pinned", tint: .caution) }
        }
        .nativeRow(selected: selected)
        .contentShape(Rectangle())
        .onAppear { loadThumbnail() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(titleText), \(subtitleText)\(item.isPinned ? ", pinned" : "")")
    }

    @ViewBuilder private var leading: some View {
        if item.kind == .image, let thumbnail {
            Image(nsImage: thumbnail).resizable().scaledToFit()
        } else if let icon = sourceIcon {
            Image(nsImage: icon).resizable().scaledToFit()
        } else {
            Image(systemName: symbol).foregroundStyle(.secondary).font(.body)
        }
    }

    private var symbol: String {
        switch item.kind {
        case .text, .richText: "doc.text"
        case .image: "photo"
        case .files: "doc"
        }
    }

    private var titleText: String {
        item.kind == .image ? "Image \(item.detail ?? "")" : (item.preview.isEmpty ? "(empty)" : item.preview)
    }

    private var subtitleText: String {
        var parts: [String] = []
        if let name = item.sourceName { parts.append(name) }
        if item.kind == .files, let detail = item.detail { parts.append(detail) }
        parts.append(Self.formatter.localizedString(for: item.date, relativeTo: Date()))
        return parts.joined(separator: " · ")
    }

    private var sourceIcon: NSImage? {
        guard let bundleID = item.sourceBundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return IconCache.shared.icon(forFile: url)
    }

    // Image rows decode a small thumbnail on demand.
    private func loadThumbnail() {
        guard item.kind == .image, thumbnail == nil, let data = store.data(for: item),
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            thumbnail = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
    }
}
