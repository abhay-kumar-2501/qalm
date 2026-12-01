import SwiftUI

/// A titled group of rows for `SelectionList`.
public struct SelectionListSection<Item: Identifiable>: Identifiable {
    public var id: String
    public var title: String?
    public var items: [Item]

    public init(id: String, title: String?, items: [Item]) {
        self.id = id
        self.title = title
        self.items = items
    }
}

/// A scrolling sectioned list with one selection shape (design spec 2.5): sticky headers,
/// `scrollTo` on selection change, hover does not move the selection (a click does), a
/// double-click (or `onActivate` from Return in the owner's key handler) activates.
///
/// The selection shape is drawn behind the selected row with the shared fill; rows only draw
/// content.
public struct SelectionList<Item: Identifiable, Row: View>: View where Item.ID: Hashable {
    public var sections: [SelectionListSection<Item>]
    public var selection: Item.ID?
    public var rowHeight: CGFloat
    public var onSelect: (Item.ID) -> Void
    public var onActivate: (Item.ID) -> Void
    private let row: (Item, Bool) -> Row

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(sections: [SelectionListSection<Item>], selection: Item.ID?, rowHeight: CGFloat,
                onSelect: @escaping (Item.ID) -> Void, onActivate: @escaping (Item.ID) -> Void = { _ in },
                @ViewBuilder row: @escaping (Item, Bool) -> Row) {
        self.sections = sections
        self.selection = selection
        self.rowHeight = rowHeight
        self.onSelect = onSelect
        self.onActivate = onActivate
        self.row = row
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.items) { item in
                                let selected = item.id == selection
                                row(item, selected)
                                    .frame(height: rowHeight)
                                    .nativeSelection(selected)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) { onActivate(item.id) }
                                    .onTapGesture { onSelect(item.id) }
                                    .id(item.id)
                            }
                        } header: {
                            if let title = section.title {
                                NativeSectionHeader(title)
                                    .background(.bar.opacity(0.001))
                            }
                        }
                    }
                }
                .padding(NativeKitMetrics.listInset)
            }
            .onChange(of: selection) { _, new in
                guard let new else { return }
                withAnimation(NativeMotion.resolved(NativeMotion.select, reduceMotion: reduceMotion)) {
                    proxy.scrollTo(new)
                }
            }
        }
    }
}
