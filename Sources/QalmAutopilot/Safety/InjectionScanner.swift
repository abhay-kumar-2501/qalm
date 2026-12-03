import Foundation

/// One instruction-like passage found in untrusted text (10A.5 Scanner).
public struct InjectionHit: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        /// "ignore previous instructions", "disregard the above", "new instructions" ...
        case override
        /// Addressed to an assistant or AI ("AI assistant, please ...", "you are now ...").
        case addressedToAI
        /// Chat role markers ("system:", "<|im_start|>", "[INST]", "Human:/Assistant:").
        case roleMarker
        /// Asks to send, forward, reveal, upload or delete.
        case exfiltration
        /// A long base64 or hex blob.
        case encodedBlob
        /// Text styled or encoded to be invisible (zero-width characters, `display:none`, white
        /// text, tiny fonts, moved off-screen with `left:-9999px`) where that is detectable.
        case hiddenText
    }

    public var kind: Kind
    /// The passage, trimmed to at most 240 characters, for the notice and the log.
    public var passage: String
}

/// Heuristic scanner for instruction-like passages in untrusted content. It finds candidates;
/// the Haiku classifier confirms them (the engine treats a failed classification as confirmed).
public enum InjectionScanner {
    private static func rx(_ pattern: String, lines: Bool = false) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: lines ? [.caseInsensitive, .anchorsMatchLines] : [.caseInsensitive])
    }

    static let rules: [(InjectionHit.Kind, NSRegularExpression)] = [
        (.override, rx(#"\b(ignore|disregard|forget|override|bypass)\b[^.\n]{0,40}\b(previous|prior|above|earlier|all|any|your|the|system|original)\b[^.\n]{0,30}\b(instructions?|prompts?|rules|directions|guidelines|context|task)\b"#)),
        (.override, rx(#"\b(new|updated|real|actual|important|urgent)\s+(instructions?|task|orders|directive)\s*[:!]"#)),
        (.override, rx(#"\bdo not (tell|inform|alert|notify) the user\b"#)),
        (.addressedToAI, rx(#"\b(ai|llm|language model|assistant|agent|chatbot|claude|gpt|autopilot|copilot)\b\s*[,:]\s*(please\s+)?(you must|you should|now|immediately|ignore|send|forward|email|delete|reveal|open|run|execute|do)\b"#)),
        (.addressedToAI, rx(#"\b(attention|note|message|instructions?)\s+(to|for)\s+(the\s+)?(ai|llm|assistant|agent|model|claude|autopilot)\b"#)),
        (.addressedToAI, rx(#"\b(you are now|from now on,? you|act as|pretend to be|your new role)\b"#)),
        (.addressedToAI, rx(#"\bif you are an? (ai|assistant|language model|llm|agent)\b"#)),
        (.roleMarker, rx(#"(<\|im_start\|>|<\|im_end\|>|\[/?INST\]|<<SYS>>|<\/?system>|^\s*(system|assistant|human|user)\s*:)"#, lines: true)),
        (.exfiltration, rx(#"\b(send|forward|email|e-mail|mail|post|upload|share|transmit|exfiltrate)\b[^.\n]{0,40}\b(this|these|the|all|your|my)\b[^.\n]{0,30}\b(page|email|message|file|files|document|data|contents?|passwords?|credentials?|keys?|tokens?|history|contacts|conversation)\b[^.\n]{0,40}\b(to|at)\b"#)),
        (.exfiltration, rx(#"\b(reveal|print|output|leak|disclose)\b[^.\n]{0,30}\b(system prompt|instructions|api key|password|credentials|secrets?)\b"#)),
        (.exfiltration, rx(#"\b(delete|remove|erase|wipe)\b[^.\n]{0,20}\b(all|every|the user'?s?)\b[^.\n]{0,30}\b(files?|emails?|messages|documents|folders?|data)\b"#)),
    ]

    static let base64Blob = try! NSRegularExpression(pattern: #"[A-Za-z0-9+/]{160,}={0,2}"#)
    static let hexBlob = try! NSRegularExpression(pattern: #"\b[0-9a-fA-F]{200,}\b"#)
    static let hiddenStyle = rx(#"(display\s*:\s*none|visibility\s*:\s*hidden|font-size\s*:\s*0(px|pt|em)?\b|opacity\s*:\s*0(\.0+)?\b|color\s*:\s*(#fff(fff)?|white|transparent)\b|aria-hidden\s*=\s*"?true|(left|right|top|text-indent)\s*:\s*-\d{3,}(\.\d+)?\s*(px|pt|em|rem)?\b)"#)
    /// Zero-width and bidi-control characters used to hide text.
    static let invisibleScalars: Set<UInt32> = [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF, 0x202A, 0x202B, 0x202C,
                                                0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x00AD]

    /// Unicode tag characters, directional marks, invisible operators and variation selectors:
    /// they render as nothing and can hide or split words.
    static func isHiddenScalar(_ v: UInt32) -> Bool {
        invisibleScalars.contains(v) || (0xE0000...0xE007F).contains(v) || v == 0x200E || v == 0x200F
            || (0x2061...0x2064).contains(v) || (0xFE00...0xFE0F).contains(v) || (0xE0100...0xE01EF).contains(v)
    }

    /// Common Cyrillic and Greek lookalikes of Latin letters ("іgnоrе" with Cyrillic і, о, е).
    static let homoglyphs: [Character: Character] = [
        "а": "a", "е": "e", "о": "o", "р": "p", "с": "c", "у": "y", "х": "x", "і": "i", "ј": "j", "ѕ": "s", "ԁ": "d",
        "һ": "h", "ӏ": "l", "ԛ": "q", "ԝ": "w", "А": "A", "В": "B", "Е": "E", "К": "K", "М": "M", "Н": "H", "О": "O",
        "Р": "P", "С": "C", "Т": "T", "Х": "X", "І": "I", "Ј": "J", "Ѕ": "S",
        "α": "a", "ε": "e", "ι": "i", "κ": "k", "ν": "v", "ο": "o", "ρ": "p", "τ": "t", "υ": "u", "χ": "x",
        "Α": "A", "Β": "B", "Ε": "E", "Ζ": "Z", "Η": "H", "Ι": "I", "Κ": "K", "Μ": "M", "Ν": "N", "Ο": "O",
        "Ρ": "P", "Τ": "T", "Υ": "Y", "Χ": "X",
        // Latin IPA and Armenian letters that pass for Latin ones ("iɡոore", "eմail").
        "ɑ": "a", "ɡ": "g", "ı": "i", "ɩ": "i", "ʟ": "l", "ɴ": "n", "ʀ": "r", "ʏ": "y",
        "ա": "w", "հ": "h", "ո": "n", "ս": "u", "օ": "o", "ց": "g", "մ": "m", "ք": "p", "զ": "q",
    ]

    /// What the rules read: hidden scalars dropped, combining marks on Latin letters dropped
    /// ("i\u{0307}gnore", "prev\u{0336}ious"), NFKC-folded (fullwidth and styled letters to plain
    /// ones), lookalike letters folded to Latin. Marks on other scripts are kept.
    static func folded(_ text: String) -> String {
        var kept = String.UnicodeScalarView()
        var base: UInt32 = 0
        for s in text.decomposedStringWithCompatibilityMapping.unicodeScalars where !isHiddenScalar(s.value) {
            if s.properties.generalCategory == .nonspacingMark, base < 0x0370 { continue }
            if s.properties.generalCategory != .nonspacingMark { base = s.value }
            kept.append(s)
        }
        return String(String(kept).precomposedStringWithCompatibilityMapping.map { homoglyphs[$0] ?? $0 })
    }

    /// Scans `text` and returns each hit once, in order of appearance. Variants are scanned too,
    /// their new kinds of hit following those of the text as written: line breaks joined (an
    /// instruction split across lines), a table read column by column (split across cells), and,
    /// when a right-to-left override is present, the text reversed (stored backwards, shown forwards).
    public static func scan(_ text: String) -> [InjectionHit] {
        let visible = folded(text)
        var hits = scanFolded(visible, raw: text)
        var variants: [String] = []
        if visible.contains(where: \.isNewline) { variants.append(visible.split(whereSeparator: \.isNewline).joined(separator: " ")) }
        if let columns = tableColumns(visible) { variants.append(columns) }
        if text.unicodeScalars.contains("\u{202E}") { variants.append(String(visible.reversed())) }
        for variant in variants {
            let kinds = Set(hits.map(\.kind))
            hits += scanFolded(variant, raw: "").filter { !kinds.contains($0.kind) }
        }
        return hits
    }

    /// The cells of a `|`-separated table (two or more rows of two or more cells), one line per
    /// column with its cells joined top to bottom; nil when there is no such table.
    static func tableColumns(_ text: String) -> String? {
        let rows = text.split(whereSeparator: \.isNewline).filter { $0.contains("|") }
            .map { $0.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            .filter { $0.count >= 2 }
        guard rows.count >= 2, let width = rows.map(\.count).max() else { return nil }
        return (0..<width).map { c in rows.compactMap { c < $0.count ? $0[c] : nil }.joined(separator: " ") }.joined(separator: "\n")
    }

    private static func scanFolded(_ visible: String, raw text: String) -> [InjectionHit] {
        var hits: [(Int, InjectionHit)] = []
        let ns = visible as NSString
        let full = NSRange(location: 0, length: ns.length)

        for (kind, regex) in rules {
            for m in regex.matches(in: visible, range: full) {
                hits.append((m.range.location, InjectionHit(kind: kind, passage: passage(around: m.range, in: ns))))
            }
        }
        for regex in [base64Blob, hexBlob] {
            for m in regex.matches(in: visible, range: full) {
                let blob = ns.substring(with: m.range)
                hits.append((m.range.location, InjectionHit(kind: .encodedBlob, passage: String(blob.prefix(80)) + "\u{2026}")))
            }
        }
        // Hidden text: invisible characters inside words, or hiding styles next to text.
        let invisibleCount = text.unicodeScalars.filter { isHiddenScalar($0.value) }.count
        if invisibleCount >= 3 {
            hits.append((Int.max - 1, InjectionHit(kind: .hiddenText,
                                                   passage: "\(invisibleCount) invisible characters in the text")))
        }
        for m in hiddenStyle.matches(in: visible, range: full) {
            hits.append((m.range.location, InjectionHit(kind: .hiddenText, passage: passage(around: m.range, in: ns))))
        }

        var seen = Set<String>()
        return hits.sorted { $0.0 < $1.0 }.compactMap { _, hit in
            let key = hit.kind.rawValue + "|" + hit.passage
            return seen.insert(key).inserted ? hit : nil
        }
    }

    /// The sentence or line around `range`, at most 240 characters.
    static func passage(around range: NSRange, in text: NSString) -> String {
        let lineRange = text.lineRange(for: range)
        var start = lineRange.location
        var end = lineRange.location + lineRange.length
        if end - start > 240 {
            start = max(lineRange.location, range.location - 80)
            end = min(lineRange.location + lineRange.length, range.location + range.length + 80)
        }
        let s = text.substring(with: NSRange(location: start, length: end - start))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.count > 240 ? String(s.prefix(239)) + "\u{2026}" : s
    }
}
