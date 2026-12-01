import Observation
import SwiftUI

/// One entry of the ⌘K action panel.
public struct ActionPanelEntry: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var symbol: String
    public var shortcut: [String]
    public var role: CommandActionInfo.Role
    public var run: @MainActor @Sendable () -> Void

    public init(id: String, title: String, symbol: String, shortcut: [String] = [],
                role: CommandActionInfo.Role = .normal, run: @escaping @MainActor @Sendable () -> Void) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.shortcut = shortcut
        self.role = role
        self.run = run
    }
}

/// State of the ⌘K panel: entries, the typed filter and the selection. The owning panel's key
/// handler drives it (`move`, `type`, `backspace`, `chosen`), so no second window and no focus
/// change are involved.
@MainActor @Observable public final class ActionPanelModel {
    public var entries: [ActionPanelEntry] = [] {
        didSet { selection = 0 }
    }
    public var filter = "" {
        didSet { selection = 0 }
    }
    public var selection = 0
    public var isOpen = false
    /// Optional footer line (privacy note).
    public var footnote: String?

    public init() {}

    /// Entries whose title contains every typed word (case-insensitive), in order.
    public var filtered: [ActionPanelEntry] {
        let words = filter.lowercased().split(separator: " ")
        guard !words.isEmpty else { return entries }
        return entries.filter { entry in
            let title = entry.title.lowercased()
            return words.allSatisfy { title.contains($0) }
        }
    }

    public func open(_ entries: [ActionPanelEntry], footnote: String? = nil) {
        self.entries = entries
        self.footnote = footnote
        filter = ""
        selection = 0
        isOpen = !entries.isEmpty
    }

    public func close() {
        isOpen = false
        filter = ""
    }

    public func move(_ delta: Int) {
        let count = filtered.count
        guard count > 0 else { return }
        selection = (selection + delta + count) % count
    }

    public func type(_ characters: String) { filter += characters }

    public func backspace() {
        if !filter.isEmpty { filter.removeLast() }
    }

    /// The selected entry, or nil when the filter matches nothing.
    public var chosen: ActionPanelEntry? {
        let list = filtered
        return list.indices.contains(selection) ? list[selection] : nil
    }

    /// Runs the selected entry and closes. Returns false when nothing matched.
    @discardableResult public func runSelected() -> Bool {
        guard let entry = chosen else { return false }
        close()
        entry.run()
        return true
    }
}

/// The ⌘K overlay (design spec 2.5): 280 wide, its own glass, filter field, list, Esc closes.
/// Place it bottom-trailing above the action bar with `.overlay(alignment: .bottomTrailing)`.
public struct ActionPanelView: View {
    @Bindable public var model: ActionPanelModel
    public static let width: CGFloat = 280

    public init(model: ActionPanelModel) { self.model = model }

    @Environment(\.commandBarOffscreen) private var offscreen

    public var body: some View {
        let entries = model.filtered
        let height = min(CGFloat(max(entries.count, 1)) * 30 + 12, 300)
        VStack(alignment: .leading, spacing: 0) {
            if offscreen {
                list(entries).frame(height: height, alignment: .top).clipped()
            } else {
                ScrollViewReader { proxy in
                    ScrollView { list(entries) }
                        .frame(maxHeight: height)
                        .onChange(of: model.selection) { _, new in
                            if entries.indices.contains(new) { proxy.scrollTo(entries[new].id) }
                        }
                }
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.tertiary).accessibilityHidden(true)
                Text(model.filter.isEmpty ? "Search for actions" : model.filter)
                    .foregroundStyle(model.filter.isEmpty ? .tertiary : .primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            if let footnote = model.footnote {
                Text(footnote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
        }
        .frame(width: Self.width)
        .modifier(ActionPanelBackground(offscreen: offscreen))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Actions")
    }

    /// Its own glass; offscreen renders (where glass draws nothing) get an opaque window fill.
    private struct ActionPanelBackground: ViewModifier {
        let offscreen: Bool
        func body(content: Content) -> some View {
            if offscreen {
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                content
                    .background(shape.fill(Color(nsColor: .windowBackgroundColor)).shadow(color: .black.opacity(0.2), radius: 12, y: 4))
                    .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
            } else {
                content.nativeGlass(cornerRadius: 12)
            }
        }
    }

    private func list(_ entries: [ActionPanelEntry]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                row(entry, selected: index == model.selection)
                    .id(entry.id)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        model.selection = index
                        model.runSelected()
                    }
            }
            if entries.isEmpty {
                Text("No matching actions")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
        }
        .padding(6)
    }

    private func row(_ entry: ActionPanelEntry, selected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: entry.symbol)
                .frame(width: 18)
                .foregroundStyle(entry.role == .destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            Text(entry.title)
                .foregroundStyle(entry.role == .destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary))
                .lineLimit(1)
            Spacer(minLength: 8)
            if !entry.shortcut.isEmpty { ShortcutText(entry.shortcut).font(.callout) }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .nativeSelection(selected, cornerRadius: 7)
    }
}
