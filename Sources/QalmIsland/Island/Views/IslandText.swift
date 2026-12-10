import AppKit
import Foundation

/// Measures the collapsed Island's text with the font it is drawn in (SF Pro, monospaced digits),
/// so the wings fit their content exactly instead of guessing from a character count.
@MainActor enum IslandText {
    /// The wing face: SF Pro medium at 13 pt with monospaced digits (`.monospacedDigit()` in SwiftUI).
    static func font(size: CGFloat = IslandConstants.wingFontSize, weight: NSFont.Weight = .medium) -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }

    /// The levels' face (`IslandStyle.levelFont`): SF Pro Rounded semibold, monospaced digits.
    static func levelFont(size: CGFloat = IslandConstants.wingFontSize) -> NSFont {
        let base = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    static func width(_ text: String, size: CGFloat = IslandConstants.wingFontSize,
                      weight: NSFont.Weight = .medium, rounded: Bool = false) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = rounded ? levelFont(size: size) : font(size: size, weight: weight)
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        return ceil(attributed.size().width)
    }

    /// `text` with every digit as 0: digits are monospaced, so the width only changes when the
    /// number of digits does (62% and 64% measure the same, the wing does not move while a key is held).
    nonisolated static func template(_ text: String) -> String {
        String(text.map { $0.isNumber && $0.isASCII ? "0" : $0 })
    }

    /// The output device's short name beside a volume glyph: 11 pt medium.
    static func deviceWidth(_ name: String) -> CGFloat {
        width(name, size: IslandConstants.minimumFontSize, weight: .medium)
    }

    /// A level's text at its widest: the first number as three digits ("62% AirPods" measures as
    /// "000% AirPods", "≈ 85 nits" as "≈ 000 nits"), so the wing never grows while a key is held.
    nonisolated static func levelTemplate(_ text: String) -> String {
        var out = ""
        var index = text.startIndex
        while index < text.endIndex, !(text[index].isNumber && text[index].isASCII) {
            out.append(text[index]); index = text.index(after: index)
        }
        guard index < text.endIndex else { return text }
        var digits = 0
        while index < text.endIndex, text[index].isNumber, text[index].isASCII {
            digits += 1; index = text.index(after: index)
        }
        out += String(repeating: "0", count: max(3, digits))
        return template(out + text[index...])
    }

    /// Width of a face's value as drawn in a wing.
    static func valueWidth(_ value: IslandFace.Value, now: Date = Date(),
                           size: CGFloat = IslandConstants.wingFontSize, rounded: Bool = false) -> CGFloat {
        switch value {
        case .none: return 0
        case .text(let text): return width(template(text), size: size, rounded: rounded)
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
        let line = NSLayoutManager().defaultLineHeight(for: NSFont.systemFont(ofSize: size))
        let count = Int((ceil(bounds.height) / max(line, 1)).rounded(.up))
        return min(max(count, 1), IslandConstants.maxMessageLines)
    }

    /// Diameter of a privacy badge dot and its gap.
    static let badgeSlot: CGFloat = 9
    /// Gap between a value and its secondary detail.
    static let detailGap: CGFloat = 4

    /// A device name without its owner (V6): "Alex's AirPods Pro" reads "AirPods Pro", as the
    /// wing has room for one short word and the owner is the least useful one. Unchanged when the
    /// first word is not a possessive or nothing would be left.
    nonisolated static func withoutOwner(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard let space = trimmed.firstIndex(of: " ") else { return trimmed }
        let first = trimmed[..<space]
        let rest = trimmed[space...].trimmingCharacters(in: .whitespaces)
        let possessive = ["'s", "\u{2019}s", "s'", "s\u{2019}"].contains { first.count > $0.count && first.hasSuffix($0) }
        return possessive && !rest.isEmpty ? rest : trimmed
    }

    /// Line height of `font` as text is laid out in it (what a SwiftUI `Text` takes per line).
    static func lineHeight(_ font: NSFont) -> CGFloat {
        ceil(NSLayoutManager().defaultLineHeight(for: font))
    }

    /// The expanded Island's fonts (`IslandExpandedContent` draws with exactly these).
    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let subtitleFont = NSFont.systemFont(ofSize: IslandConstants.minimumFontSize)
    static let messageFont = NSFont.systemFont(ofSize: IslandConstants.messageFontSize)
    static let lineFont = NSFont.monospacedDigitSystemFont(ofSize: IslandConstants.minimumFontSize, weight: .regular)

    /// The expanded Island's rows for what it shows (V4), measured with the fonts that draw them.
    /// `shapeWidth` and `ear`: the expanded shape's width and its top ear (0 for the pill), which
    /// set the width a notice's message wraps in.
    static func expandedLayout(face: IslandFace?, readout: Bool, trayRows: Int, actions: Bool,
                               topInset: CGFloat, shapeWidth: CGFloat, ear: CGFloat) -> IslandExpandedLayout {
        var text = lineHeight(titleFont)
        if let subtitle = face?.subtitle {
            if face?.isNotice == true {
                let width = IslandExpandedLayout.messageWidth(shapeWidth: shapeWidth, ear: ear)
                text += 2 + CGFloat(lines(subtitle, width: width)) * lineHeight(messageFont)
            } else {
                text += 2 + lineHeight(subtitleFont)
            }
        } else if face?.waveform == true {
            text += 2 + lineHeight(subtitleFont)          // music: "artist · app" under the track
        }
        let line = lineHeight(lineFont)
        return IslandExpandedLayout(topInset: topInset, header: max(IslandConstants.expandedSymbolFrame, text),
                                    extraLine: face?.extraLine == nil ? nil : line, bar: face?.level != nil,
                                    readoutLine: readout ? line : nil, trayRows: trayRows, actions: actions,
                                    isNotice: face?.isNotice == true)
    }

    /// What the wings must hold for `face`, with `badges` privacy dots after the value: each
    /// piece's width as it is drawn (V1), the symbol's from `IslandSymbolView` itself.
    static func wingContent(_ face: IslandFace, badges: Int = 0) -> IslandWingContent {
        let isLevel = face.level != nil
        func measure(_ size: CGFloat) -> CGFloat {
            // A level's value is drawn in the levels' rounded face, its bar under it (no strip).
            var value = valueWidth(face.value, size: size, rounded: isLevel)
            // A level never resizes the wings as it moves: room for three digits from the start,
            // for "Muted" beside a percentage (mute toggles in place), and for the "≈" of an
            // estimate beside a measured luminance (the read can come and go).
            if isLevel, case .text(let text) = face.value {
                var widest = [levelTemplate(text)]
                if text.hasSuffix("%") || text == "Muted" { widest += ["000%", "Muted"] }
                if text.hasSuffix("nits"), !text.hasPrefix("≈") { widest.append(levelTemplate("≈ " + text)) }
                for candidate in widest { value = max(value, width(candidate, size: size, rounded: true)) }
            }
            if let detail = face.detail {
                // Stacked under the value in the wing (the notch row holds two short lines).
                value = max(value, width(template(detail), size: IslandConstants.minimumFontSize, weight: .medium))
            }
            return value + CGFloat(badges) * badgeSlot
        }
        let music = face.showsCover
        // A volume readout's device name follows the glyph in the left wing.
        // A level keeps its press-mark slot ("+", "−", max) after the glyph, shown or not: the left
        // wing is as wide as the value's, so this costs no width.
        let left = IslandSymbolView.width(battery: face.battery != nil, music: music)
            + (face.wingDevice.map { IslandConstants.symbolGap + deviceWidth($0) } ?? 0)
            + (isLevel ? IslandConstants.levelMarkSlot + IslandConstants.levelMarkGap : 0)
        let smallLeft = IslandSymbolView.width(battery: face.battery != nil, music: music, size: IslandConstants.tightGlyphSize)
        if face.waveform {
            // A declared width (the bars are drawn at exactly this size), whatever the value says.
            let width = IslandWaveformView.width + CGFloat(badges) * badgeSlot
            return IslandWingContent(left: left, right: width, compactRight: width, bar: false, trailing: .waveform,
                                     smallLeft: smallLeft)
        }
        let hasValue = face.value != .none || badges > 0
        // A level's bar sits under its value inside the right wing, so the shape stays the same
        // symmetric wings as every live activity (no strip under the notch).
        return IslandWingContent(left: left, right: hasValue ? measure(IslandConstants.wingFontSize) : 0,
                                 compactRight: hasValue ? measure(IslandConstants.minimumFontSize) : 0,
                                 bar: false, smallLeft: smallLeft)
    }
}
