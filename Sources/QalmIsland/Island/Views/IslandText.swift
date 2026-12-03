import AppKit
import Foundation

/// Measures the collapsed Island's text with the font it is drawn in (SF Pro, monospaced digits),
/// so the wings fit their content exactly instead of guessing from a character count.
@MainActor enum IslandText {
    /// The wing face: SF Pro medium at 13 pt with monospaced digits (`.monospacedDigit()` in SwiftUI).
    static func font(size: CGFloat = IslandConstants.wingFontSize, weight: NSFont.Weight = .medium) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    static func width(_ text: String, size: CGFloat = IslandConstants.wingFontSize,
                      weight: NSFont.Weight = .medium) -> CGFloat {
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
    static func valueWidth(_ value: IslandFace.Value, now: Date = Date(),
                           size: CGFloat = IslandConstants.wingFontSize) -> CGFloat {
        switch value {
        case .none: return 0
        case .text(let text): return width(template(text), size: size)
        case .countdown(let until): return width(until.timeIntervalSince(now) >= 3600 ? "0:00:00" : "00:00", size: size)
        case .stopwatch: return width("0:00:00", size: size)
        }
    }

    /// A value short enough for a wing (round 2 E#5, E#9): figure-space padding removed, then as
    /// many whole space-separated fields as fit `maxWingCharacters` (at least the first), and a
    /// single field longer than that cut with an ellipsis. "21.6W 41°C 82%" reads "21.6W"; a
    /// word in capitals reads in sentence case ("AWAKE" reads "Awake").
    nonisolated static func wingText(_ text: String, limit: Int = IslandConstants.maxWingCharacters) -> String {
        let fields = text.replacingOccurrences(of: "\u{2007}", with: " ")
            .split(whereSeparator: { $0 == " " || $0 == "\u{00A0}" }).map(String.init)
        guard var result = fields.first else { return "" }
        for field in fields.dropFirst() {
            let next = result + " " + field
            guard next.count <= limit else { break }
            result = next
        }
        if result.count > limit { result = String(result.prefix(max(1, limit - 1))) + "…" }
        return sentenceCase(result)
    }

    /// An all-capitals word of letters ("AWAKE") in sentence case; anything else unchanged (units
    /// such as "W" or "GB", and mixed text, keep their case).
    nonisolated static func sentenceCase(_ text: String) -> String {
        let letters = text.filter(\.isLetter)
        guard letters.count >= 3, letters.allSatisfy({ $0.isUppercase }), text.allSatisfy({ $0.isLetter || $0 == " " })
        else { return text }
        return String(text.prefix(1)) + text.dropFirst().lowercased()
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
        func measure(_ size: CGFloat) -> CGFloat {
            var value = valueWidth(face.value, size: size)
            // A level never resizes the wings as it moves: room for "100%" from the start.
            if face.level != nil { value = max(value, width("100%", size: size)) }
            if let detail = face.detail {
                // Stacked under the value in the wing (the notch row holds two short lines).
                value = max(value, width(template(detail), size: IslandConstants.minimumFontSize, weight: .medium))
            }
            return value + CGFloat(badges) * badgeSlot
        }
        let left = face.battery == nil ? IslandConstants.symbolWidth : IslandConstants.batteryGlyphWidth
        let hasValue = face.value != .none || badges > 0
        return IslandWingContent(left: left, right: hasValue ? measure(IslandConstants.wingFontSize) : 0,
                                 compactRight: hasValue ? measure(IslandConstants.minimumFontSize) : 0,
                                 bar: face.level != nil)
    }
}
