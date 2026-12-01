import Foundation

/// One block of a Markdown reply (paragraph, heading, list, quote, table, rule or code).
struct MarkdownBlock: Identifiable, Equatable, Sendable {
    enum Alignment: Equatable, Sendable { case leading, center, trailing }

    struct ListItem: Equatable, Sendable {
        /// 0 or 1 (an indent of 2+ spaces or a tab is 1; deeper clamps to 1).
        var level: Int
        var ordered: Bool
        /// For ordered items, the number written ("3." is 3).
        var number: Int?
        /// nil: not a task item; false: "[ ]"; true: "[x]" or "[X]".
        var task: Bool?
        /// Item text with the marker and task box removed.
        var text: String
    }

    struct Table: Equatable, Sendable {
        var header: [String]
        /// One per header column.
        var alignments: [Alignment]
        /// Each row is padded or truncated to `header.count`.
        var rows: [[String]]
    }

    enum Kind: Equatable, Sendable {
        case paragraph
        /// 1...4; ##### and ###### clamp to 4.
        case heading(Int)
        case list
        case blockquote
        case table
        case rule
        /// `language` is the first word of the fence info string, lowercased.
        case code(language: String?, isOpen: Bool)
    }

    /// Position in the parse result.
    let index: Int
    var kind: Kind
    /// The exact raw lines of this block joined with "\n" (cache key for rendering).
    var source: String
    /// Block content without markup (see `MarkdownBlocks` for what each kind keeps).
    var text: String
    var items: [ListItem] = []
    var table: Table? = nil

    /// Stable identity: index plus a kind tag.
    var id: String { "\(index)-\(kindTag)" }

    /// "p", "h", "list", "quote", "table", "hr" or "code" (open or closed).
    var kindTag: String {
        switch kind {
        case .paragraph: return "p"
        case .heading: return "h"
        case .list: return "list"
        case .blockquote: return "quote"
        case .table: return "table"
        case .rule: return "hr"
        case .code: return "code"
        }
    }
}

/// Splits Markdown into blocks. Line based and tolerant of an unfinished tail,
/// because the input is a streaming reply that grows between calls.
enum MarkdownBlocks {
    static func parse(_ text: String) -> [MarkdownBlock] {
        var parser = MarkdownParser(text)
        return parser.run()
    }
}

// MARK: - Parser

private struct MarkdownParser {
    private let lines: [Substring]
    private var blocks: [MarkdownBlock] = []

    init(_ text: String) {
        let normalized = text.utf8.contains(13) ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
        lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
    }

    mutating func run() -> [MarkdownBlock] {
        let n = lines.count
        var i = 0
        while i < n {
            let line = lines[i]
            if Self.isBlank(line) { i += 1; continue }

            if let fence = Self.openingFence(line) {
                i = parseCode(at: i, fence: fence)
            } else if let h = Self.heading(line) {
                append(.heading(h.level), i, i + 1, text: h.text)
                i += 1
            } else if Self.isRule(line) {
                append(.rule, i, i + 1)
                i += 1
            } else if Self.isQuote(line) {
                var j = i
                var body: [String] = []
                while j < n, Self.isQuote(lines[j]) {
                    body.append(Self.quoteContent(lines[j]))
                    j += 1
                }
                append(.blockquote, i, j, text: body.joined(separator: "\n"))
                i = j
            } else if Self.listItem(line) != nil {
                i = parseList(at: i)
            } else if let t = tableAt(i) {
                i = parseTable(at: i, header: t.header, alignments: t.alignments)
            } else {
                var j = i + 1
                while j < n, !Self.isBlank(lines[j]), !startsBlock(at: j) { j += 1 }
                let text = lines[i..<j].map { String(Self.dropLeadingSpaces($0)) }.joined(separator: "\n")
                append(.paragraph, i, j, text: text)
                i = j
            }
        }
        return blocks
    }

    private mutating func append(
        _ kind: MarkdownBlock.Kind, _ from: Int, _ to: Int, text: String = "",
        items: [MarkdownBlock.ListItem] = [], table: MarkdownBlock.Table? = nil
    ) {
        blocks.append(MarkdownBlock(
            index: blocks.count, kind: kind,
            source: lines[from..<to].joined(separator: "\n"),
            text: text, items: items, table: table))
    }

    // MARK: Block parsers

    private mutating func parseCode(at i: Int, fence: Fence) -> Int {
        let n = lines.count
        var j = i + 1
        var closed = false
        while j < n {
            if Self.closes(lines[j], fence) { closed = true; break }
            j += 1
        }
        var bodyEnd = j
        var end = closed ? j + 1 : j
        // An open fence ending in a newline leaves an empty last line that is not content yet.
        if !closed, bodyEnd > i + 1, lines[bodyEnd - 1].isEmpty, bodyEnd == n {
            bodyEnd -= 1
            end -= 1
        }
        let body = lines[(i + 1)..<bodyEnd].joined(separator: "\n")
        append(.code(language: fence.language, isOpen: !closed), i, end, text: body)
        return closed ? j + 1 : n
    }

    private mutating func parseList(at i: Int) -> Int {
        let n = lines.count
        var items: [MarkdownBlock.ListItem] = []
        var j = i
        while j < n {
            let l = lines[j]
            if Self.isBlank(l) || Self.isRule(l) { break }
            if let item = Self.listItem(l) {
                items.append(item)
            } else if !items.isEmpty, Self.indentWidth(l) >= 2, Self.openingFence(l) == nil {
                let extra = Self.trim(l)
                let last = items.count - 1
                items[last].text = items[last].text.isEmpty ? String(extra) : items[last].text + " " + extra
            } else {
                break
            }
            j += 1
        }
        append(.list, i, j, items: items)
        return j
    }

    private mutating func parseTable(at i: Int, header: [String], alignments: [MarkdownBlock.Alignment]) -> Int {
        let n = lines.count
        var j = i + 2
        var rows: [[String]] = []
        while j < n, lines[j].contains("|") {
            var cells = Self.splitCells(lines[j])
            if cells.count > header.count {
                cells = Array(cells.prefix(header.count))
            } else {
                while cells.count < header.count { cells.append("") }
            }
            rows.append(cells)
            j += 1
        }
        append(.table, i, j, table: .init(header: header, alignments: alignments, rows: rows))
        return j
    }

    // MARK: Block detection

    /// True when the line at `j` would start a block other than a paragraph.
    private func startsBlock(at j: Int) -> Bool {
        let l = lines[j]
        return Self.openingFence(l) != nil || Self.heading(l) != nil || Self.isRule(l)
            || Self.isQuote(l) || Self.listItem(l) != nil || tableAt(j) != nil
    }

    /// A table starts at `j` when that line has a pipe and the next line is a matching delimiter row.
    private func tableAt(_ j: Int) -> (header: [String], alignments: [MarkdownBlock.Alignment])? {
        guard j + 1 < lines.count, lines[j].contains("|"), lines[j + 1].contains("|") else { return nil }
        let header = Self.splitCells(lines[j])
        guard let aligns = Self.delimiterAlignments(lines[j + 1], columns: header.count) else { return nil }
        return (header, aligns)
    }

    // MARK: Line helpers

    private struct Fence {
        var char: Character
        var count: Int
        var language: String?
    }

    private static func isBlank(_ s: Substring) -> Bool {
        s.allSatisfy { $0.isWhitespace }
    }

    private static func trim(_ s: Substring) -> Substring {
        var r = s
        while let f = r.first, f.isWhitespace { r.removeFirst() }
        while let l = r.last, l.isWhitespace { r.removeLast() }
        return r
    }

    private static func dropLeadingSpaces(_ s: Substring) -> Substring {
        s.drop(while: { $0 == " " || $0 == "\t" })
    }

    /// Leading whitespace width: a space is 1, a tab is 4.
    private static func indentWidth(_ s: Substring) -> Int {
        var w = 0
        for c in s {
            if c == " " { w += 1 } else if c == "\t" { w += 4 } else { break }
        }
        return w
    }

    private static func openingFence(_ line: Substring) -> Fence? {
        let t = trim(line)
        guard let c = t.first, c == "`" || c == "~" else { return nil }
        let count = t.prefix(while: { $0 == c }).count
        guard count >= 3 else { return nil }
        let info = trim(t.dropFirst(count))
        if c == "`", info.contains("`") { return nil }
        let word = info.split(whereSeparator: { $0.isWhitespace }).first
        return Fence(char: c, count: count, language: word.map { String($0).lowercased() })
    }

    private static func closes(_ line: Substring, _ fence: Fence) -> Bool {
        let t = trim(line)
        return t.count >= fence.count && t.allSatisfy { $0 == fence.char }
    }

    private static func heading(_ line: Substring) -> (level: Int, text: String)? {
        guard indentWidth(line) <= 3, !line.hasPrefix("\t") else { return nil }
        let t = dropLeadingSpaces(line)
        let hashes = t.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = t.dropFirst(hashes)
        if let f = rest.first, f != " ", f != "\t" { return nil }
        var title = trim(rest)
        var stripped = title
        while stripped.last == "#" { stripped.removeLast() }
        if stripped.isEmpty || stripped.last?.isWhitespace == true { title = trim(stripped) }
        return (min(hashes, 4), String(title))
    }

    private static func isRule(_ line: Substring) -> Bool {
        var mark: Character?
        var count = 0
        for c in line {
            if c == " " || c == "\t" { continue }
            guard c == "-" || c == "*" || c == "_" else { return false }
            if let m = mark, m != c { return false }
            mark = c
            count += 1
        }
        return count >= 3
    }

    private static func isQuote(_ line: Substring) -> Bool {
        var spaces = 0
        for c in line {
            if c == " " { spaces += 1; if spaces > 3 { return false } } else { return c == ">" }
        }
        return false
    }

    private static func quoteContent(_ line: Substring) -> String {
        var t = dropLeadingSpaces(line)
        t.removeFirst()  // ">"
        if t.first == " " { t.removeFirst() }
        return String(t)
    }

    private static func listItem(_ line: Substring) -> MarkdownBlock.ListItem? {
        let rest = dropLeadingSpaces(line)
        guard let first = rest.first else { return nil }
        let level = indentWidth(line) >= 2 ? 1 : 0
        var ordered = false
        var number: Int?
        var after: Substring
        if first == "-" || first == "*" || first == "+" {
            after = rest.dropFirst()
        } else if first >= "0" && first <= "9" {
            let digits = rest.prefix(while: { $0 >= "0" && $0 <= "9" })
            guard digits.count <= 9 else { return nil }
            let r = rest.dropFirst(digits.count)
            guard let m = r.first, m == "." || m == ")" else { return nil }
            ordered = true
            number = Int(digits)
            after = r.dropFirst()
        } else {
            return nil
        }
        if let c = after.first, c != " ", c != "\t" { return nil }
        var text = trim(after)
        var task: Bool?
        for (box, value) in [("[ ]", false), ("[x]", true), ("[X]", true)] {
            if text == box || text.hasPrefix(box + " ") {
                task = value
                text = trim(text.dropFirst(3))
                break
            }
        }
        return MarkdownBlock.ListItem(level: level, ordered: ordered, number: number, task: task, text: String(text))
    }

    /// Cells of a table line: strips outer pipes, splits on unescaped `|`, trims, unescapes `\|`.
    private static func splitCells(_ line: Substring) -> [String] {
        var t = trim(line)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|"), !t.hasSuffix("\\|") { t.removeLast() }
        var cells: [String] = []
        var cur = ""
        var it = t.makeIterator()
        var pending = it.next()
        while let c = pending {
            pending = it.next()
            if c == "\\", pending == "|" {
                cur.append("|")
                pending = it.next()
            } else if c == "|" {
                cells.append(trimString(cur))
                cur = ""
            } else {
                cur.append(c)
            }
        }
        cells.append(trimString(cur))
        return cells
    }

    private static func trimString(_ s: String) -> String {
        String(trim(Substring(s)))
    }

    /// Alignments when `line` is a delimiter row with exactly `columns` cells, otherwise nil.
    private static func delimiterAlignments(_ line: Substring, columns: Int) -> [MarkdownBlock.Alignment]? {
        let cells = splitCells(line)
        guard cells.count == columns else { return nil }
        var out: [MarkdownBlock.Alignment] = []
        for cell in cells {
            let left = cell.hasPrefix(":")
            let right = cell.hasSuffix(":")
            let dashes = cell.dropFirst(left ? 1 : 0).dropLast(right ? 1 : 0)
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            out.append(right ? (left ? .center : .trailing) : .leading)
        }
        return out
    }
}
