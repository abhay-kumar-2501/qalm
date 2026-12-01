import AppKit
import SwiftUI

/// In-house code tinting (design spec 2.5): comments, strings, numbers, keywords and type
/// names, for Swift, JS/TS, Python, Go, Rust, C, shell, SQL, JSON and HTML (tags and
/// attributes). Pure tokenizer; over 400 lines or 32 KB the text is returned plain.
public enum CodeTint {
    public enum TokenKind: String, Sendable, Equatable { case plain, keyword, string, number, type, comment }

    public struct Token: Sendable, Equatable {
        public var kind: TokenKind
        /// UTF-16 range in the source.
        public var range: NSRange
        public init(kind: TokenKind, range: NSRange) {
            self.kind = kind
            self.range = range
        }
    }

    public static let maxLines = 400
    public static let maxBytes = 32 * 1024

    /// True when `code` is small enough to tint.
    public static func isTintable(_ code: String) -> Bool {
        guard code.utf8.count <= maxBytes else { return false }
        var lines = 1
        for byte in code.utf8 where byte == 10 {
            lines += 1
            if lines > maxLines { return false }
        }
        return true
    }

    /// Best guess of the language: "swift", "javascript", "python", "go", "rust", "c", "shell",
    /// "sql", "json", "html"; nil when it does not look like code.
    public static func guessLanguage(_ code: String) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#!") {
            let shebang = trimmed.prefix { $0 != "\n" }
            if shebang.contains("python") { return "python" }
            if shebang.contains("node") || shebang.contains("deno") || shebang.contains("bun") { return "javascript" }
            if shebang.contains("swift") { return "swift" }
            return "shell"
        }
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
           trimmed.utf8.count <= maxBytes, let data = trimmed.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: data)) != nil {
            return "json"
        }
        if trimmed.hasPrefix("<") && (trimmed.contains("</") || trimmed.lowercased().hasPrefix("<!doctype")) { return "html" }
        let checks: [(String, [String])] = [
            ("swift", ["func ", "let ", "var ", "guard ", "import SwiftUI", "import Foundation", "struct ", "@MainActor"]),
            ("python", ["def ", "import ", "self.", "elif ", "None", "print("]),
            ("go", ["func ", "package ", ":= ", "fmt."]),
            ("rust", ["fn ", "let mut ", "impl ", "pub fn", "::"]),
            ("javascript", ["const ", "function ", "=> ", "console.", "export "]),
            ("sql", ["SELECT ", "FROM ", "WHERE ", "INSERT ", "select ", "from "]),
            ("c", ["#include", "int main", "printf(", "->"]),
            ("shell", ["echo ", "fi\n", "then", "$(", "export "]),
        ]
        var best: (String, Int)?
        for (language, markers) in checks {
            let hits = markers.reduce(0) { $0 + (trimmed.contains($1) ? 1 : 0) }
            if hits >= 2, hits > (best?.1 ?? 0) { best = (language, hits) }
        }
        return best?.0
    }

    /// The canonical name of a language or file extension ("ts" → "javascript", "zsh" →
    /// "shell"); nil when unknown.
    public static func canonicalLanguage(_ name: String) -> String? {
        switch name.lowercased() {
        case "swift": "swift"
        case "javascript", "js", "jsx", "mjs", "cjs", "typescript", "ts", "tsx", "node": "javascript"
        case "python", "py", "python3": "python"
        case "go", "golang": "go"
        case "rust", "rs": "rust"
        case "c", "h", "cpp", "c++", "cc", "hpp", "objc", "m", "objective-c": "c"
        case "shell", "sh", "bash", "zsh", "fish", "command": "shell"
        case "sql", "sqlite", "psql", "mysql": "sql"
        case "json", "jsonc": "json"
        case "html", "htm", "xml", "svg", "plist", "xhtml": "html"
        default: nil
        }
    }

    /// Tokens of `code` (non-plain only), in source order. `language` nil = guess, `""` = prose
    /// (no tokens, as `CommandPreview.text` defines it); an unknown name gets a generic set.
    public static func tokens(_ code: String, language: String?) -> [Token] {
        guard isTintable(code), !code.isEmpty, language != "" else { return [] }
        let resolved = language.map { canonicalLanguage($0) ?? "" } ?? guessLanguage(code) ?? ""
        let chars = Array(code.utf16)
        if resolved == "html" { return htmlTokens(chars) }
        var scanner = Scanner(chars: chars, language: resolved)
        return scanner.run()
    }

    /// `code` as an attributed string in the code font with token colours (spec 2.2).
    public static func attributed(_ code: String, language: String?) -> AttributedString {
        let mutable = NSMutableAttributedString(string: code, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.labelColor,
        ])
        for token in tokens(code, language: language) {
            mutable.addAttribute(.foregroundColor, value: color(for: token.kind), range: token.range)
        }
        return (try? AttributedString(mutable, including: \.appKit)) ?? AttributedString(code)
    }

    public static func color(for kind: TokenKind) -> NSColor {
        switch kind {
        case .plain: .labelColor
        case .keyword: .systemPink
        case .string: .systemOrange
        case .number: .systemPurple
        case .type: .systemTeal
        case .comment: .secondaryLabelColor
        }
    }

    // MARK: Scanner (everything but HTML)

    private struct Scanner {
        let chars: [UInt16]
        let language: String
        let keywords: Set<String>
        let caseInsensitive: Bool
        let lineComments: [[UInt16]]
        let blockComment: Bool
        var tokens: [Token] = []

        init(chars: [UInt16], language: String) {
            self.chars = chars
            self.language = language
            keywords = CodeTint.keywordSet(for: language)
            caseInsensitive = language == "sql"
            lineComments = switch language {
            case "python", "shell": [Array("#".utf16)]
            case "sql": [Array("--".utf16)]
            case "json": []
            case "": [Array("//".utf16), Array("#".utf16)]
            default: [Array("//".utf16)]
            }
            blockComment = !["python", "shell", "json"].contains(language)
        }

        func at(_ i: Int) -> UInt16 { i >= 0 && i < chars.count ? chars[i] : 0 }

        static func isLetter(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c > 127 }
        static func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
        static func isHex(_ c: UInt16) -> Bool { isDigit(c) || (c >= 97 && c <= 102) || (c >= 65 && c <= 70) }

        func matches(_ marker: [UInt16], at i: Int) -> Bool {
            guard i + marker.count <= chars.count else { return false }
            for (k, c) in marker.enumerated() where chars[i + k] != c { return false }
            return true
        }

        /// `#` starts a shell or Python comment only at a word boundary (`$#`, `${#a}` are not).
        func lineCommentStarts(at i: Int) -> Bool {
            for marker in lineComments where matches(marker, at: i) {
                guard marker == [35], i > 0, language != "python" else { return true }
                let before = chars[i - 1]
                switch language {
                case "shell": if before == 32 || before == 9 || before == 10 || before == 59 { return true }
                default: if before == 10 { return true }   // unknown language: "#" only at a line start
                }
            }
            return false
        }

        mutating func add(_ kind: TokenKind, _ start: Int, _ end: Int) {
            guard end > start else { return }
            tokens.append(Token(kind: kind, range: NSRange(location: start, length: end - start)))
        }

        mutating func run() -> [Token] {
            var i = 0
            let n = chars.count
            while i < n {
                let c = chars[i]
                if lineCommentStarts(at: i) {
                    var j = i
                    while j < n, chars[j] != 10 { j += 1 }
                    add(.comment, i, j)
                    i = j
                    continue
                }
                if blockComment, c == 47, at(i + 1) == 42 {   // /* … */
                    var j = i + 2
                    while j < n, !(chars[j] == 42 && at(j + 1) == 47) { j += 1 }
                    j = min(j + 2, n)
                    add(.comment, i, j)
                    i = j
                    continue
                }
                if c == 34 || c == 39 || c == 96 {   // " ' `
                    // Rust and Swift lifetimes / generics like 'a are not strings.
                    if c == 39, language == "rust", Self.isLetter(at(i + 1)), at(i + 2) != 39 {
                        i += 1
                        continue
                    }
                    let end = scanString(from: i, quote: c)
                    add(.string, i, end)
                    i = end
                    continue
                }
                if Self.isDigit(c) || (c == 46 && Self.isDigit(at(i + 1)) && !Self.isLetter(at(i - 1))) {
                    if i > 0, Self.isLetter(chars[i - 1]) || Self.isDigit(chars[i - 1]) { i += 1; continue }
                    let end = scanNumber(from: i)
                    add(.number, i, end)
                    i = end
                    continue
                }
                if Self.isLetter(c) || c == 64 || (c == 35 && language == "c") {   // @attribute, #include
                    var j = i + 1
                    while j < n, Self.isLetter(chars[j]) || Self.isDigit(chars[j]) { j += 1 }
                    let word = String(utf16CodeUnits: Array(chars[i..<j]), count: j - i)
                    let key = caseInsensitive ? word.uppercased() : word
                    if keywords.contains(key), !(language == "shell" && isPathOrHostPart(i, j)) {
                        add(.keyword, i, j)
                    } else if language != "json", language != "sql", language != "shell",
                              chars[i] >= 65, chars[i] <= 90, j - i > 1 {
                        add(.type, i, j)
                    }
                    i = j
                    continue
                }
                i += 1
            }
            return tokens
        }

        /// A shell word that is part of a path, host or option (`example.test`, `/bin/test`,
        /// `--set`), not a command.
        func isPathOrHostPart(_ start: Int, _ end: Int) -> Bool {
            let before = at(start - 1), after = at(end)
            return [46, 47, 45, 58, 61, 64].contains(before) || [46, 47, 61].contains(after)
        }

        /// End of a string literal: escapes, Python and Swift triple quotes, multi-line
        /// backticks and shell single quotes; an unterminated plain string stops at the line end.
        func scanString(from start: Int, quote: UInt16) -> Int {
            let n = chars.count
            let triple = (language == "python" || language == "swift" || language == "") && at(start + 1) == quote && at(start + 2) == quote
            if triple {
                var j = start + 3
                while j < n {
                    if chars[j] == 92 { j += 2; continue }
                    if chars[j] == quote, at(j + 1) == quote, at(j + 2) == quote { return j + 3 }
                    j += 1
                }
                return n
            }
            let multiline = quote == 96 || (language == "shell" && quote != 96)
            let escapes = !(language == "shell" && quote == 39)
            var j = start + 1
            while j < n {
                let ch = chars[j]
                if escapes, ch == 92 { j += 2; continue }
                if ch == quote { return j + 1 }
                if ch == 10, !multiline { return j }
                j += 1
            }
            return n
        }

        /// `0x1F`, `0b1010`, `0o17`, `1_000`, `3.14`, `1e-9`, `2.5f`, `10u`.
        func scanNumber(from start: Int) -> Int {
            let n = chars.count
            var j = start
            if chars[j] == 48, j + 1 < n, [120, 88, 98, 66, 111, 79].contains(chars[j + 1]) {   // 0x 0b 0o
                j += 2
                while j < n, Self.isHex(chars[j]) || chars[j] == 95 { j += 1 }
                return j
            }
            var sawDot = false
            while j < n {
                let ch = chars[j]
                if Self.isDigit(ch) || ch == 95 { j += 1; continue }
                if ch == 46, !sawDot, Self.isDigit(at(j + 1)) { sawDot = true; j += 1; continue }
                if ch == 101 || ch == 69 {   // exponent
                    var k = j + 1
                    if at(k) == 43 || at(k) == 45 { k += 1 }
                    if Self.isDigit(at(k)) {
                        j = k
                        while j < n, Self.isDigit(chars[j]) { j += 1 }
                    }
                    break
                }
                break
            }
            // Type suffixes: 2.5f, 10u, 10L, 100n, 1i32.
            while j < n, Self.isLetter(chars[j]) || Self.isDigit(chars[j]) {
                guard j - start < 40 else { break }
                j += 1
            }
            return j
        }
    }

    // MARK: HTML and XML

    /// Tag names as keywords, attribute names as types, quoted values as strings, `<!-- -->`
    /// comments and entities as numbers. Text between tags stays plain (an apostrophe in prose
    /// is not a string).
    private static func htmlTokens(_ chars: [UInt16]) -> [Token] {
        var tokens: [Token] = []
        let n = chars.count
        func add(_ kind: TokenKind, _ start: Int, _ end: Int) {
            if end > start { tokens.append(Token(kind: kind, range: NSRange(location: start, length: end - start))) }
        }
        func isNameChar(_ c: UInt16) -> Bool {
            Scanner.isLetter(c) || Scanner.isDigit(c) || c == 45 || c == 58 || c == 46
        }
        func starts(_ text: String, at i: Int) -> Bool {
            let marker = Array(text.utf16)
            guard i + marker.count <= n else { return false }
            return Array(chars[i..<(i + marker.count)]) == marker
        }
        var i = 0
        while i < n {
            let c = chars[i]
            if c == 60 {   // <
                if starts("<!--", at: i) {
                    var j = i + 4
                    while j < n, !starts("-->", at: j) { j += 1 }
                    j = min(j + 3, n)
                    add(.comment, i, j)
                    i = j
                    continue
                }
                var j = i + 1
                if j < n, chars[j] == 47 || chars[j] == 33 || chars[j] == 63 { j += 1 }   // </ <! <?
                let nameStart = j
                while j < n, isNameChar(chars[j]) { j += 1 }
                add(.keyword, nameStart, j)
                // Attributes until '>'.
                while j < n, chars[j] != 62 {
                    let ch = chars[j]
                    if ch == 34 || ch == 39 {
                        var k = j + 1
                        while k < n, chars[k] != ch { k += 1 }
                        k = min(k + 1, n)
                        add(.string, j, k)
                        j = k
                    } else if Scanner.isLetter(ch) {
                        var k = j
                        while k < n, isNameChar(chars[k]) { k += 1 }
                        add(.type, j, k)
                        j = k
                    } else {
                        j += 1
                    }
                }
                i = min(j + 1, n)
                continue
            }
            if c == 38 {   // &amp; &#160;
                var j = i + 1
                while j < n, j - i < 12, Scanner.isLetter(chars[j]) || Scanner.isDigit(chars[j]) || chars[j] == 35 { j += 1 }
                if j < n, chars[j] == 59 {
                    add(.number, i, j + 1)
                    i = j + 1
                    continue
                }
            }
            i += 1
        }
        return tokens
    }

    // MARK: Keywords (about 120 distinct words in all)

    static func keywordSet(for language: String) -> Set<String> {
        switch language {
        case "swift": swift
        case "javascript", "typescript": js
        case "python": python
        case "go": go
        case "rust": rust
        case "c": c
        case "shell": shell
        case "sql": sql
        case "json": ["true", "false", "null"]
        default: swift.union(js).union(python)
        }
    }

    static let swift: Set<String> = [
        "func", "let", "var", "if", "else", "guard", "return", "struct", "class", "enum", "protocol", "extension",
        "import", "public", "private", "fileprivate", "internal", "open", "static", "self", "Self", "init", "deinit",
        "switch", "case", "default", "for", "in", "while", "repeat", "break", "continue", "true", "false", "nil",
        "async", "await", "throws", "throw", "rethrows", "try", "some", "any", "where", "do", "catch", "defer",
        "typealias", "associatedtype", "inout", "mutating", "nonisolated", "actor", "lazy", "weak", "final",
        "override", "is", "as", "super", "@MainActor", "@escaping", "@Sendable", "@State", "@Binding",
        "@Observable", "@available", "@discardableResult", "@objc", "@Test",
    ]
    static let js: Set<String> = [
        "const", "let", "var", "function", "return", "if", "else", "for", "while", "do", "class", "extends", "new",
        "this", "super", "import", "export", "from", "default", "async", "await", "true", "false", "null",
        "undefined", "typeof", "instanceof", "interface", "type", "enum", "implements", "switch", "case", "break",
        "continue", "try", "catch", "finally", "throw", "of", "in", "delete", "void", "yield", "static", "get",
        "set", "public", "private", "protected", "readonly", "as", "keyof", "declare", "namespace",
    ]
    static let python: Set<String> = [
        "def", "class", "return", "if", "elif", "else", "for", "while", "in", "is", "import", "from", "as", "with",
        "try", "except", "finally", "raise", "None", "True", "False", "self", "lambda", "pass", "yield", "and",
        "or", "not", "global", "nonlocal", "assert", "del", "break", "continue", "async", "await", "match", "case",
    ]
    static let go: Set<String> = [
        "func", "package", "import", "return", "if", "else", "for", "range", "var", "const", "type", "struct",
        "interface", "go", "defer", "nil", "true", "false", "map", "chan", "select", "switch", "case", "default",
        "break", "continue", "fallthrough", "goto", "make", "new", "len", "append", "error", "string", "int",
        "bool", "byte",
    ]
    static let rust: Set<String> = [
        "fn", "let", "mut", "impl", "pub", "struct", "enum", "trait", "use", "mod", "match", "if", "else", "return",
        "self", "Self", "true", "false", "loop", "while", "for", "in", "const", "static", "crate", "super",
        "where", "as", "ref", "move", "async", "await", "dyn", "unsafe", "type", "extern", "break", "continue",
        "Some", "None", "Ok", "Err",
    ]
    static let c: Set<String> = [
        "int", "char", "void", "return", "if", "else", "for", "while", "do", "struct", "typedef", "static",
        "const", "unsigned", "signed", "long", "short", "double", "float", "sizeof", "NULL", "switch", "case",
        "default", "break", "continue", "enum", "union", "extern", "volatile", "goto", "bool", "true", "false",
        "#include", "#define", "#ifdef", "#ifndef", "#endif", "#if", "#else", "#pragma", "#import",
        "class", "namespace", "template", "public", "private", "nullptr", "auto",
    ]
    static let shell: Set<String> = [
        "if", "then", "else", "elif", "fi", "for", "do", "done", "while", "until", "case", "esac", "echo",
        "export", "local", "function", "return", "in", "exit", "set", "unset", "readonly", "shift", "source",
        "printf", "read", "test", "cd", "trap", "eval", "exec",
    ]
    /// Matched case-insensitively (stored upper case).
    static let sql: Set<String> = [
        "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE", "JOIN", "LEFT", "RIGHT",
        "INNER", "OUTER", "FULL", "ON", "GROUP", "BY", "ORDER", "LIMIT", "OFFSET", "AND", "OR", "NOT", "NULL", "AS",
        "CREATE", "TABLE", "DROP", "ALTER", "INDEX", "PRIMARY", "KEY", "FOREIGN", "REFERENCES", "DISTINCT",
        "HAVING", "UNION", "ALL", "IN", "IS", "LIKE", "BETWEEN", "CASE", "WHEN", "THEN", "ELSE", "END", "EXISTS",
        "COUNT", "SUM", "AVG", "MIN", "MAX", "ASC", "DESC", "WITH", "TRUE", "FALSE", "INTEGER", "TEXT", "VARCHAR",
    ]
}
