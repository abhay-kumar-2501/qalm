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

/// The empty query's footer line: `⌃⌥ +  Space  A  V  Tab  D …` in keycaps (spec 2.7, 5.8).
struct CommandBarPrefixStrip: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 4) {
            HUDKeycap("⌃", compact: true)
            HUDKeycap("⌥", compact: true)
            Text("+")
                .font(HUDFont.micro)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
            ForEach(keys, id: \.self) { HUDKeycap($0, compact: true) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .frame(height: CommandBarLayout.footerHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold Control and Option, then press " + keys.map(HUDKeycap.spoken).joined(separator: ", "))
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
                    .font(.system(size: 14))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if index < 9 {
                Text("⌘\(index + 1)")
                    .font(.system(size: 11, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: CommandBarLayout.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(selected ? Color.accentColor.opacity(0.25) : Color.clear))
    }
}

struct CommandIconView: View {
    let icon: CommandIcon

    var body: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 16))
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
