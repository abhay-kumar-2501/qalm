import CoreGraphics

/// The command bar's geometry (design spec 3.2). Pure; the panel height is a function of the
/// sections on screen so it can be tested without a window.
public enum CommandBarLayout {
    /// Panel width.
    public static let width: CGFloat = 760
    /// Field zone height.
    public static let fieldHeight: CGFloat = 60
    public static let fieldLeadingInset: CGFloat = 20
    public static let fieldTrailingInset: CGFloat = 16
    public static let glyphBox: CGFloat = 22
    public static let glyphGap: CGFloat = 12
    /// The body (results) scrolls beyond this height.
    public static let maxBodyHeight: CGFloat = 420
    /// Inset of the list from the panel edge.
    public static let listInset: CGFloat = 6
    public static let rowHeight: CGFloat = 40
    public static let iconBox: CGFloat = 28
    public static let rowGap: CGFloat = 10
    public static let rowPadding: CGFloat = 10
    public static let sectionHeaderHeight: CGFloat = 24
    /// Hero answer card height (plus `listInset` above and below).
    public static let heroHeight: CGFloat = 112
    public static let heroCornerRadius: CGFloat = 14
    /// Detail pane width; the list takes the rest (319 beside a 1 pt divider).
    public static let detailWidth: CGFloat = 440
    public static let detailPadding: CGFloat = 16
    /// A body with the detail pane open is at least this high, so a short list still gives the
    /// preview room.
    public static let detailMinBodyHeight: CGFloat = 300
    public static let actionBarHeight: CGFloat = 36
    /// Hairline under the field and above the action bar.
    public static let divider: CGFloat = 1
    /// Glass corner radius.
    public static let cornerRadius: CGFloat = 24
    /// 60 + 1 + 420 + 1 + 36.
    public static let maxHeight: CGFloat = fieldHeight + divider + maxBodyHeight + divider + actionBarHeight
    /// Emoji grid (spec 3.7).
    public static let emojiColumns = 8
    public static let emojiRows = 4
    public static let emojiCell: CGFloat = 48
    /// Width of the inline slider while it has focus.
    public static let sliderWidth: CGFloat = 160
    /// Most suggestions on the empty query.
    public static let suggestionLimit = 5

    /// List width with or without the detail pane.
    public static func listWidth(detailOpen: Bool) -> CGFloat {
        detailOpen ? width - detailWidth - divider : width
    }

    /// The item drawn as the hero card: the top hit when it carries an answer, else the first
    /// answer of the Answers section. Every other answer is a compact row.
    public static func heroItemID(_ sections: [CommandSection]) -> String? {
        for section in sections {
            switch section.kind {
            case .topHit:
                if let item = section.items.first, item.preview?.answer != nil { return item.id }
            case .group(.answers):
                return section.items.first { $0.preview?.answer != nil }?.id
            default:
                continue
            }
        }
        return nil
    }

    /// Height of one section's content (header included), as drawn.
    public static func sectionHeight(_ section: CommandSection, heroID: String?, emojiGrid: Bool) -> CGFloat {
        let header = section.title == nil ? 0 : sectionHeaderHeight
        if case .group(.emoji) = section.kind, emojiGrid {
            return header + CGFloat(emojiGridRows(count: section.items.count)) * emojiCell
        }
        var total = header
        for item in section.items {
            total += item.id == heroID ? heroHeight + 2 * listInset : rowHeight
        }
        return total
    }

    /// Rows of the emoji grid for `count` entries (at most `emojiRows`).
    public static func emojiGridRows(count: Int) -> Int {
        min((count + emojiColumns - 1) / emojiColumns, emojiRows)
    }

    /// Body height for `sections`, clamped to `maxBodyHeight`; 0 when there is nothing to show.
    public static func bodyHeight(_ sections: [CommandSection], emojiGrid: Bool = false, detailOpen: Bool = false) -> CGFloat {
        let rows = sections.filter { !$0.items.isEmpty }
        guard !rows.isEmpty else { return 0 }
        let hero = heroItemID(rows)
        var total = 2 * listInset
        for section in rows { total += sectionHeight(section, heroID: hero, emojiGrid: emojiGrid) }
        if detailOpen { total = max(total, detailMinBodyHeight) }
        return min(total, maxBodyHeight)
    }

    /// Panel height: field, then (divider, body, divider) when there are results, then the
    /// action bar (which draws its own hairline). Never above `maxHeight`.
    public static func height(_ sections: [CommandSection], emojiGrid: Bool = false, detailOpen: Bool = false) -> CGFloat {
        let body = bodyHeight(sections, emojiGrid: emojiGrid, detailOpen: detailOpen)
        let middle = body > 0 ? divider + body + divider : 0
        return min(fieldHeight + middle + actionBarHeight, maxHeight)
    }

    /// The top edge of the panel for a screen, chosen once when the bar opens (75% up), and low
    /// enough that even the tallest panel fits above the bottom. Fixed while the results grow
    /// and shrink, so the search field never jumps.
    public static func topEdge(visible: CGRect) -> CGFloat {
        let wanted = visible.minY + visible.height * 0.75
        return min(max(wanted, visible.minY + min(maxHeight, visible.height)), visible.maxY)
    }

    /// The panel frame for a top edge and height, kept inside the screen's visible area (below
    /// the menu bar, above the Dock). Only the height gives: a short screen shrinks the panel
    /// (the results scroll). The left edge is clamped too, for screens narrower than the panel.
    public static func fittedFrame(x: CGFloat, top: CGFloat, height: CGFloat, visible: CGRect) -> CGRect {
        let fitted = min(height, visible.height)
        let edge = min(max(top, visible.minY + fitted), visible.maxY)
        let left = max(min(x, visible.maxX - width), visible.minX)
        return CGRect(x: left, y: edge - fitted, width: width, height: fitted)
    }
}
