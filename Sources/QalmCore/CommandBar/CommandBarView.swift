import AppKit
import Observation
import SwiftUI

@MainActor @Observable final class CommandBarModel {
    var rows: [CommandItem] = []
    var selection = 0
    var onRun: ((Int) -> Void)?
    /// Keys after `⌃⌥ +` in the empty-query footer (spec 2.7); empty hides the footer.
    var footerKeys: [String] = []
    var queryIsEmpty = true

    var showsFooter: Bool { queryIsEmpty && !footerKeys.isEmpty }
}

struct CommandBarResultsView: View {
    let model: CommandBarModel

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, item in
                CommandBarRow(item: item, index: index, selected: index == model.selection)
                    .contentShape(Rectangle())
                    .onTapGesture { model.onRun?(index) }
            }
        }
        .padding(.vertical, model.rows.isEmpty ? 0 : CommandBarLayout.listPadding)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) {
            if model.showsFooter { CommandBarPrefixStrip(keys: model.footerKeys) }
        }
    }
}

/// The empty query's footer line: `⌃⌥ +  Space  A  V  Tab  D …` as shortcut text (spec 2.7).
struct CommandBarPrefixStrip: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 10) {
            Text("⌃⌥ +")
            ForEach(keys, id: \.self) { Text($0) }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .frame(height: CommandBarLayout.footerHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold Control and Option, then press " + keys.map(ShortcutText.spoken).joined(separator: ", "))
    }
}

struct CommandBarRow: View {
    let item: CommandItem
    let index: Int
    let selected: Bool

    var body: some View {
        HStack(spacing: 10) {
            CommandIconView(icon: item.icon)
                .frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: CommandBarLayout.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.25) : Color.clear))
    }
}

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
