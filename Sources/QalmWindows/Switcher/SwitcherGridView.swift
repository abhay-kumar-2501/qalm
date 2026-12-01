import AppKit
import QalmCore
import SwiftUI

/// The switcher's grid (design spec 4.4): 216 × 150 tiles, up to 4 columns × 2 rows visible.
/// Each tile is the window's thumbnail aspect-fit in a 10-radius well (only with the opt-in and
/// Screen Recording), or its position glyph until an image arrives and for windows there is
/// nothing to capture; the app icon overlaps the well's bottom-left corner; the title is under it.
struct SwitcherGridView: View {
    static let spacing: CGFloat = 10
    static let inset: CGFloat = 12

    let session: SwitcherSession
    let screens: [ScreenInfo]
    let thumbnails: WindowThumbnailStore?
    let icon: @MainActor (SwitcherRow) -> NSImage?
    let onClick: @MainActor (SwitcherRow.ID) -> Void

    static func width(count: Int) -> CGFloat {
        let columns = CGFloat(min(max(count, 1), SwitcherGrid.columns))
        return columns * SwitcherGrid.tileSize.width + (columns - 1) * spacing + inset * 2
    }

    static func height(count: Int) -> CGFloat {
        let rows = CGFloat(min(max((count + SwitcherGrid.columns - 1) / SwitcherGrid.columns, 1), SwitcherGrid.visibleRows))
        return rows * SwitcherGrid.tileSize.height + (rows - 1) * spacing + inset * 2
    }

    /// Plain stacks instead of a scroll view (offscreen renders).
    var staticLayout = false

    var body: some View {
        if staticLayout {
            staticGrid
        } else {
            scrollingGrid
        }
    }

    /// Rows of tiles without lazy containers, first two rows only.
    private var staticGrid: some View {
        let rows = session.visible
        let perRow = SwitcherGrid.columns
        let rowCount = min((rows.count + perRow - 1) / perRow, SwitcherGrid.visibleRows)
        return VStack(alignment: .leading, spacing: Self.spacing) {
            ForEach(0..<rowCount, id: \.self) { r in
                HStack(spacing: Self.spacing) {
                    ForEach(Array(rows.enumerated()).filter { $0.offset / perRow == r }, id: \.element.id) { index, row in
                        tile(row, selected: index == session.selectedIndex)
                    }
                }
            }
        }
        .padding(Self.inset)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var scrollingGrid: some View {
        let columns = Array(repeating: GridItem(.fixed(SwitcherGrid.tileSize.width), spacing: Self.spacing),
                            count: min(max(session.visible.count, 1), SwitcherGrid.columns))
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: Self.spacing) {
                    ForEach(Array(session.visible.enumerated()), id: \.element.id) { index, row in
                        tile(row, selected: index == session.selectedIndex)
                            .id(row.id)
                            .onTapGesture { onClick(row.id) }
                    }
                }
                .padding(Self.inset)
            }
            .onChange(of: session.selected?.id) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func tile(_ row: SwitcherRow, selected: Bool) -> some View {
        let size = SwitcherGrid.tileSize
        let wellHeight = size.height - 30
        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.quaternary.opacity(0.6))
                Group {
                    if let number = row.windowNumber, let image = thumbnails?.images[number] {
                        Image(decorative: image, scale: 2)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .transition(.opacity)
                    } else {
                        MiniScreenView(spec: MiniScreenBuilder.positionGlyph(frame: row.frame, screens: screens),
                                       showsWallpaper: false)
                            .padding(10)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                appIcon(row)
                    .frame(width: 24, height: 24)
                    .offset(x: 6, y: 8)
            }
            .frame(width: size.width - 12, height: wellHeight)
            Text(row.title)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.leading, 34)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(6)
        .frame(width: size.width, height: size.height)
        .nativeSelection(selected)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.title), \(row.appName)")
        .accessibilityValue(SwitcherSections.badgeLabels(row, displayName: nil).joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }

    @ViewBuilder
    private func appIcon(_ row: SwitcherRow) -> some View {
        if let image = icon(row) {
            Image(nsImage: image).resizable()
        } else {
            Image(systemName: "macwindow").foregroundStyle(.secondary)
        }
    }
}
