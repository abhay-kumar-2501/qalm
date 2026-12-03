import AppKit
import Foundation

/// Measures the collapsed Island's text with the font it is drawn in (SF Pro, monospaced digits),
/// so the wings fit their content exactly instead of guessing from a character count.
@MainActor enum IslandText {
    /// The wing face: SF Pro semibold at 13 pt with monospaced digits (`.monospacedDigit()` in SwiftUI).
    static func font(size: CGFloat = IslandConstants.wingFontSize, weight: NSFont.Weight = .semibold) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    static func width(_ text: String, size: CGFloat = IslandConstants.wingFontSize,
                      weight: NSFont.Weight = .semibold) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let attributed = NSAttributedString(string: text, attributes: [.font: font(size: size, weight: weight)])
        return ceil(attributed.size().width)
    }

    /// `text` with every digit as 0: digits are monospaced, so the width only changes when the
    /// number of digits does (62% and 64% measure the same, the wing does not move while a key is held).
    static func template(_ text: String) -> String {
        String(text.map { $0.isNumber && $0.isASCII ? "0" : $0 })
    }

    /// Width of a face's value as drawn in a wing.
    static func valueWidth(_ value: IslandFace.Value, now: Date = Date()) -> CGFloat {
        switch value {
        case .none: return 0
        case .text(let text): return width(template(text))
        case .countdown(let until): return width(until.timeIntervalSince(now) >= 3600 ? "0:00:00" : "00:00")
        case .stopwatch: return width("0:00:00")
        }
    }

    /// Lines `text` takes wrapped to `width` at the expanded message size, 1 to `maxMessageLines`.
    static func lines(_ text: String, width: CGFloat, size: CGFloat = IslandConstants.messageFontSize) -> Int {
        guard !text.isEmpty, width > 0 else { return 1 }
        let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size)])
        let bounds = attributed.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                             options: [.usesLineFragmentOrigin, .usesFontLeading])
        let lineHeight = NSLayoutManager().defaultLineHeight(for: NSFont.systemFont(ofSize: size))
        let count = Int((ceil(bounds.height) / max(lineHeight, 1)).rounded(.up))
        return min(max(count, 1), IslandConstants.maxMessageLines)
    }

    /// Diameter of a privacy badge dot and its gap.
    static let badgeSlot: CGFloat = 9
    /// Gap between a value and its secondary detail.
    static let detailGap: CGFloat = 4

    /// What the wings must hold for `face`, with `badges` privacy dots after the value.
    static func wingContent(_ face: IslandFace, badges: Int = 0) -> IslandWingContent {
        var value = valueWidth(face.value)
        // A level never resizes the wings as it moves: room for "100%" from the start.
        if face.level != nil { value = max(value, width("100%")) }
        if let detail = face.detail {
            // Stacked under the value in the wing (the notch row holds two short lines).
            value = max(value, width(template(detail), size: IslandConstants.minimumFontSize, weight: .medium))
        }
        let right = value + CGFloat(badges) * badgeSlot
        let left = face.battery == nil ? IslandConstants.symbolWidth : IslandConstants.batteryGlyphWidth
        return IslandWingContent(left: left, right: right, bar: face.level != nil)
    }
}
