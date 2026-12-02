import AppKit
import QalmCore
import SwiftUI

/// The history list (design spec 6.1): sections with sticky headers, 48 pt rows, one sliding
/// selection, ⌘1…⌘9 badges while ⌘ is held.
struct ClipboardListView: View {
    @Bindable var model: ClipboardPanelModel
    @Environment(\.clipboardOffscreen) private var offscreen

    static let rowHeight: CGFloat = 48

    var body: some View {
        let badges = badgeNumbers
        Group {
            if model.sections.isEmpty {
                Text(model.store.items.isEmpty ? "Nothing copied yet." : "No matches.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if offscreen {
                // `ImageRenderer` cannot draw a scroll view; draw the first screenful flat.
                VStack(spacing: 0) {
                    ForEach(model.sections) { section in
                        if let title = section.title { NativeSectionHeader(title) }
                        ForEach(section.items) { item in
                            row(item, selected: item.id == model.selectedID, badge: badges[item.id])
                                .frame(height: Self.rowHeight)
                                .nativeSelection(item.id == model.selectedID)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(NativeKitMetrics.listInset)
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
            } else {
                SelectionList(sections: model.sections, selection: model.selectedID, rowHeight: Self.rowHeight,
                              onSelect: { model.selectedID = $0 },
                              onActivate: { id in
                                  model.selectedID = id
                                  model.handle(.paste)
                              }) { item, selected in
                    row(item, selected: selected, badge: badges[item.id])
                }
                .nativeAnimation(NativeMotion.settle, value: model.rows.map(\.id))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Clipboard history")
    }

    private func row(_ item: ClipboardItem, selected: Bool, badge: Int?) -> some View {
        ClipboardRowView(item: item, model: model, selected: selected, badge: badge)
    }

    /// ⌘1…⌘9 numbers of the first nine visible rows, while ⌘ is held.
    private var badgeNumbers: [UUID: Int] {
        guard model.showsBadges else { return [:] }
        var map: [UUID: Int] = [:]
        for (index, item) in model.visibleRows.prefix(9).enumerated() { map[item.id] = index + 1 }
        return map
    }
}

/// One history row: tile, title, meta line, pin and time (or the ⌘n badge).
struct ClipboardRowView: View {
    let item: ClipboardItem
    let model: ClipboardPanelModel
    let selected: Bool
    let badge: Int?

    var body: some View {
        HStack(spacing: 10) {
            TypeTile(ClipboardTile.kind(for: item, thumbnail: model.thumbnails[item.id],
                                        linkIcon: model.linkInfo[item.preview]?.icon,
                                        fileURL: firstFileURL), size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(ClipboardPanelText.title(for: item))
                    .font(NativeType.rowTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(ClipboardPanelText.meta(for: item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if item.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            if let badge {
                ShortcutText(["⌘", "\(badge)"])
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(ClipboardSections.timeLabel(for: item.date, now: model.now(), calendar: model.calendar))
                    .font(NativeType.meta)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 8)
        .task(id: item.id) {
            if item.kind == .image { await model.loadThumbnail(for: item) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var firstFileURL: URL? {
        switch item.resolvedFlavor {
        case .files: model.store.fileURLs(for: item).first
        case .path: URL(fileURLWithPath: ClipboardClassifier.expandedPath(item.preview))
        default: nil
        }
    }

    private var accessibilityText: String {
        var parts = [item.resolvedFlavor.title, ClipboardPanelText.title(for: item), ClipboardPanelText.meta(for: item),
                     ClipboardSections.timeLabel(for: item.date, now: model.now(), calendar: model.calendar)]
        if item.isPinned { parts.append("pinned") }
        if let badge { parts.append("Command \(badge) pastes") }
        return parts.joined(separator: ", ")
    }
}

/// Which `TypeTile` a row shows (design spec 6.2 "Tile").
enum ClipboardTile {
    static func kind(for item: ClipboardItem, thumbnail: CGImage?, linkIcon: CGImage?, fileURL: URL?) -> TypeTileKind {
        switch item.resolvedFlavor {
        case .color:
            if let color = ColorParsing.parse(item.preview) { return .color(hex: ColorParsing.hexString(color)) }
            return .symbol("paintpalette")
        case .link:
            if let linkIcon { return .image(linkIcon) }
            let host = URL(string: item.preview)?.host ?? item.preview
            let registrable = ClipboardActions.registrableHost(host)
            if item.preview.lowercased().hasPrefix("mailto:") { return .symbol("envelope") }
            return .monogram(String(registrable.prefix(1)), seed: registrable)
        case .email: return .symbol("envelope")
        case .phone: return .symbol("phone")
        case .code: return .symbol("curlybraces")
        case .number: return .symbol("number")
        case .path:
            if let fileURL { return .fileIcon(fileURL, count: 1) }
            return .symbol("folder")
        case .text: return .symbol("textformat")
        case .richText: return .symbol("textformat.alt")
        case .image:
            if let thumbnail { return .image(thumbnail) }
            return .symbol("photo")
        case .files:
            let count = Int(item.detail?.split(separator: " ").first ?? "") ?? 1
            if let fileURL { return .fileIcon(fileURL, count: count) }
            return .symbol("doc.on.doc")
        }
    }
}
