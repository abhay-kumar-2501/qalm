import AppKit
import SwiftUI

/// In-house code tinting (design spec 2.5): comments, strings, numbers, keywords and type
/// names, for Swift, JS/TS, Python, Go, Rust, C, shell, SQL, JSON and HTML. Pure tokenizer;
/// over 400 lines or 32 KB the text is returned plain.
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
        code.utf8.count <= maxBytes && code.reduce(into: 1) { if $1 == "\n" { $0 += 1 } } <= maxLines
    }

    /// Best guess of the language: "swift", "javascript", "python", "go", "rust", "c", "shell",
    /// "sql", "json", "html"; nil when it does not look like code.
    public static func guessLanguage(_ code: String) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#!") {
            if trimmed.contains("python") { return "python" }
            return "shell"
        }
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")),
           let data = trimmed.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil {
            return "json"
        }
        if trimmed.hasPrefix("<") && trimmed.contains("</") { return "html" }
        let checks: [(String, [String])] = [
            ("swift", ["func ", "let ", "var ", "guard ", "import SwiftUI", "struct ", "@MainActor"]),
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

    /// Tokens of `code` (non-plain only), in source order. `language` nil = guess.
    public static func tokens(_ code: String, language: String?) -> [Token] {
        guard isTintable(code) else { return [] }
        let language = language ?? guessLanguage(code) ?? ""
        let keywords = keywordSet(for: language)
        let commentLine: [String] = switch language {
        case "python", "shell": ["#"]
        case "sql": ["--"]
        case "json", "html": []
        default: ["//"]
        }
        let blockComment = !["python", "shell", "json", "html"].contains(language)
        let text = code as NSString
        let length = text.length
        var tokens: [Token] = []
        var i = 0
        func char(_ at: Int) -> unichar { at < length ? text.character(at: at) : 0 }
        func isIdentStart(_ c: unichar) -> Bool {
            (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 64
        }
        func isDigit(_ c: unichar) -> Bool { c >= 48 && c <= 57 }
        while i < length {
            let c = char(i)
            // Line comments.
            if let marker = commentLine.first(where: { text.length - i >= $0.utf16.count && text.substring(with: NSRange(location: i, length: $0.utf16.count)) == $0 }) {
                _ = marker
                var j = i
                while j < length, char(j) != 10 { j += 1 }
                tokens.append(Token(kind: .comment, range: NSRange(location: i, length: j - i)))
                i = j
                continue
            }
            if blockComment, c == 47, char(i + 1) == 42 {   // /*
                var j = i + 2
                while j < length, !(char(j) == 42 && char(j + 1) == 47) { j += 1 }
                j = min(j + 2, length)
                tokens.append(Token(kind: .comment, range: NSRange(location: i, length: j - i)))
                i = j
                continue
            }
            if c == 34 || c == 39 || c == 96 {   // " ' `
                var j = i + 1
                while j < length, char(j) != c, char(j) != 10 || c == 96 {
                    if char(j) == 92 { j += 1 }
                    j += 1
                }
                j = min(j + 1, length)
                tokens.append(Token(kind: .string, range: NSRange(location: i, length: j - i)))
                i = j
                continue
            }
            if isDigit(c), i == 0 || !isIdentStart(char(i - 1)) {
                var j = i
                while j < length, isDigit(char(j)) || char(j) == 46 || char(j) == 95 || char(j) == 120
                        || (char(j) >= 97 && char(j) <= 102) || (char(j) >= 65 && char(j) <= 70) { j += 1 }
                tokens.append(Token(kind: .number, range: NSRange(location: i, length: j - i)))
                i = j
                continue
            }
            if isIdentStart(c) {
                var j = i
                while j < length, isIdentStart(char(j)) || isDigit(char(j)) { j += 1 }
                let word = text.substring(with: NSRange(location: i, length: j - i))
                if keywords.contains(word) {
                    tokens.append(Token(kind: .keyword, range: NSRange(location: i, length: j - i)))
                } else if language != "json", let first = word.unicodeScalars.first,
                          CharacterSet.uppercaseLetters.contains(first), word.count > 1 {
                    tokens.append(Token(kind: .type, range: NSRange(location: i, length: j - i)))
                }
                i = j
                continue
            }
            i += 1
        }
        return tokens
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

    static let swift: Set<String> = ["func", "let", "var", "if", "else", "guard", "return", "struct", "class", "enum",
                                     "protocol", "extension", "import", "public", "private", "static", "self", "Self",
                                     "init", "switch", "case", "default", "for", "in", "while", "true", "false", "nil",
                                     "async", "await", "throws", "try", "some", "any", "@MainActor", "where", "do", "catch"]
    static let js: Set<String> = ["const", "let", "var", "function", "return", "if", "else", "for", "while", "class",
                                  "new", "this", "import", "export", "from", "async", "await", "true", "false", "null",
                                  "undefined", "typeof", "interface", "type"]
    static let python: Set<String> = ["def", "class", "return", "if", "elif", "else", "for", "while", "in", "import",
                                      "from", "as", "with", "try", "except", "None", "True", "False", "self", "lambda",
                                      "pass", "yield", "and", "or", "not"]
    static let go: Set<String> = ["func", "package", "import", "return", "if", "else", "for", "range", "var", "const",
                                  "type", "struct", "interface", "go", "defer", "nil", "true", "false", "map", "chan"]
    static let rust: Set<String> = ["fn", "let", "mut", "impl", "pub", "struct", "enum", "trait", "use", "mod", "match",
                                    "if", "else", "return", "self", "Self", "true", "false", "loop", "while", "for", "in"]
    static let c: Set<String> = ["int", "char", "void", "return", "if", "else", "for", "while", "struct", "typedef",
                                 "static", "const", "unsigned", "long", "double", "float", "sizeof", "NULL", "#include"]
    static let shell: Set<String> = ["if", "then", "else", "fi", "for", "do", "done", "while", "case", "esac", "echo",
                                     "export", "local", "function", "return", "in"]
    static let sql: Set<String> = ["SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "SET", "DELETE",
                                   "JOIN", "LEFT", "RIGHT", "ON", "GROUP", "BY", "ORDER", "LIMIT", "AND", "OR", "NOT",
                                   "NULL", "AS", "CREATE", "TABLE", "select", "from", "where", "join", "on", "and", "or"]
}
