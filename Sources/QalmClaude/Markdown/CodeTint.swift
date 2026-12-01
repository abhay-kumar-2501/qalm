import Foundation

/// A small hand-written syntax tinter for code blocks. No regex; one pass over the text.
enum CodeTint {
    enum Language: String, Sendable, CaseIterable { case swift, python, javascript, json, bash }
    enum Token: Equatable, Sendable { case keyword, string, comment, number }
    struct Span: Equatable, Sendable {
        var token: Token
        var range: Range<String.Index>
    }

    /// Code with more lines than this is not tinted.
    static let maxLines = 400

    /// Maps a fence tag to a language (case-insensitive); nil when unknown.
    static func language(for tag: String?) -> Language? {
        guard let tag else { return nil }
        switch tag.trimmingCharacters(in: .whitespaces).lowercased() {
        case "swift": return .swift
        case "python", "py": return .python
        case "javascript", "js", "jsx", "typescript", "ts", "tsx", "mjs": return .javascript
        case "json", "jsonc": return .json
        case "bash", "sh", "zsh", "shell", "console": return .bash
        default: return nil
        }
    }

    /// Token spans in order, non-overlapping. Empty when the code has more than `maxLines` lines.
    static func spans(in code: String, language: Language) -> [Span] {
        var newlines = 0
        for b in code.utf8 where b == 10 { newlines += 1 }
        let lineCount = code.utf8.last == 10 ? newlines : newlines + 1
        if lineCount > maxLines { return [] }
        var scanner = Scanner(code: code, language: language)
        scanner.run()
        return scanner.spans
    }

    /// (token, substring) pairs, handy for tests.
    static func tokens(in code: String, language: Language) -> [(Token, String)] {
        spans(in: code, language: language).map { ($0.token, String(code[$0.range])) }
    }

    // MARK: Keyword sets

    private static let swiftKeywords: Set<String> = [
        "let", "var", "func", "if", "else", "guard", "return", "struct", "class", "enum", "protocol",
        "extension", "import", "for", "in", "while", "switch", "case", "default", "break", "continue",
        "true", "false", "nil", "self", "Self", "init", "static", "private", "public", "internal",
        "fileprivate", "open", "final", "async", "await", "throws", "throw", "try", "catch", "do",
        "some", "any", "where", "inout", "mutating", "defer", "actor",
    ]
    private static let pythonKeywords: Set<String> = [
        "def", "class", "if", "elif", "else", "return", "import", "from", "as", "for", "in", "while",
        "try", "except", "finally", "with", "lambda", "yield", "None", "True", "False", "and", "or",
        "not", "is", "pass", "break", "continue", "raise", "global", "nonlocal", "async", "await",
    ]
    private static let jsKeywords: Set<String> = [
        "const", "let", "var", "function", "return", "if", "else", "for", "while", "do", "switch",
        "case", "default", "break", "continue", "new", "class", "extends", "import", "export", "from",
        "as", "async", "await", "try", "catch", "finally", "throw", "typeof", "instanceof", "in", "of",
        "true", "false", "null", "undefined", "this", "interface", "type", "enum", "implements",
    ]
    private static let jsonKeywords: Set<String> = ["true", "false", "null"]
    private static let bashKeywords: Set<String> = [
        "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until", "case", "esac",
        "function", "return", "local", "export", "echo", "exit",
    ]

    private static func keywords(for language: Language) -> Set<String> {
        switch language {
        case .swift: return swiftKeywords
        case .python: return pythonKeywords
        case .javascript: return jsKeywords
        case .json: return jsonKeywords
        case .bash: return bashKeywords
        }
    }

    // MARK: Scanner

    private struct Scanner {
        typealias Index = String.Index

        let u: String.UnicodeScalarView
        let language: Language
        let keywords: Set<String>
        var spans: [Span] = []

        init(code: String, language: Language) {
            u = code.unicodeScalars
            self.language = language
            keywords = CodeTint.keywords(for: language)
        }

        private func at(_ i: Index) -> Unicode.Scalar? { i < u.endIndex ? u[i] : nil }

        private func next(_ i: Index, _ n: Int = 1) -> Index {
            u.index(i, offsetBy: n, limitedBy: u.endIndex) ?? u.endIndex
        }

        private func peek(_ i: Index, _ n: Int) -> Unicode.Scalar? {
            let j = next(i, n)
            return at(j)
        }

        private static func isDigit(_ c: Unicode.Scalar) -> Bool { c.value >= 48 && c.value <= 57 }

        private static func isIdentStart(_ c: Unicode.Scalar, dollar: Bool) -> Bool {
            (c.value >= 65 && c.value <= 90) || (c.value >= 97 && c.value <= 122) || c == "_" || (dollar && c == "$")
        }

        private static func isIdentPart(_ c: Unicode.Scalar, dollar: Bool) -> Bool {
            isIdentStart(c, dollar: dollar) || isDigit(c)
        }

        private static func isWordLike(_ c: Unicode.Scalar) -> Bool {
            c == "_" || isDigit(c) || c.properties.isAlphabetic
        }

        private mutating func add(_ token: Token, _ from: Index, _ to: Index) {
            spans.append(Span(token: token, range: from..<to))
        }

        mutating func run() {
            var i = u.startIndex
            let end = u.endIndex
            let hasSlashComments = language == .swift || language == .javascript
            let hasHashComments = language == .python || language == .bash
            let dollarIdent = language == .javascript

            while i < end {
                let c = u[i]

                if c == " " || c == "\t" || c == "\n" || c == "\r" { i = next(i); continue }

                // Comments
                if hasSlashComments, c == "/", let n = peek(i, 1) {
                    if n == "/" {
                        let e = lineEnd(from: i)
                        add(.comment, i, e)
                        i = e
                        continue
                    }
                    if n == "*" {
                        let e = blockCommentEnd(from: i)
                        add(.comment, i, e)
                        i = e
                        continue
                    }
                }
                if hasHashComments, c == "#" {
                    var starts = true
                    if language == .bash, i > u.startIndex {
                        let p = u[u.index(before: i)]
                        starts = p == " " || p == "\t" || p == "\n" || p == "\r"
                    }
                    if starts {
                        let e = lineEnd(from: i)
                        add(.comment, i, e)
                        i = e
                        continue
                    }
                }

                // Strings
                if isStringQuote(c) {
                    let e = stringEnd(from: i, quote: c)
                    add(.string, i, e)
                    i = e
                    continue
                }

                // Numbers
                if Self.isDigit(c) {
                    let prevWord: Bool = {
                        guard i > u.startIndex else { return false }
                        return Self.isWordLike(u[u.index(before: i)])
                    }()
                    let e = numberEnd(from: i)
                    if !prevWord { add(.number, i, e) }
                    i = e
                    continue
                }

                // Identifiers and keywords
                if Self.isIdentStart(c, dollar: dollarIdent) {
                    var e = next(i)
                    while e < end, Self.isIdentPart(u[e], dollar: dollarIdent) { e = next(e) }
                    if keywords.contains(String(u[i..<e])) { add(.keyword, i, e) }
                    i = e
                    continue
                }

                i = next(i)
            }
        }

        private func isStringQuote(_ c: Unicode.Scalar) -> Bool {
            switch language {
            case .swift, .json: return c == "\""
            case .python, .bash: return c == "\"" || c == "'"
            case .javascript: return c == "\"" || c == "'" || c == "`"
            }
        }

        /// End of the line (before the newline).
        private func lineEnd(from i: Index) -> Index {
            var e = i
            while e < u.endIndex, u[e] != "\n" { e = next(e) }
            return e
        }

        private func blockCommentEnd(from i: Index) -> Index {
            var e = next(i, 2)
            while e < u.endIndex {
                if u[e] == "*", peek(e, 1) == "/" { return next(e, 2) }
                e = next(e)
            }
            return u.endIndex
        }

        private func stringEnd(from start: Index, quote: Unicode.Scalar) -> Index {
            let triple = (language == .swift || language == .python) && peek(start, 1) == quote && peek(start, 2) == quote
            if triple { return tripleEnd(from: start, quote: quote) }
            let multiline = language == .javascript && quote == "`"
            let escapes = !(language == .bash && quote == "'")
            var i = next(start)
            while i < u.endIndex {
                let c = u[i]
                if escapes, c == "\\" {
                    i = next(i)
                    if let n = at(i), multiline || n != "\n" { i = next(i) }
                    continue
                }
                if c == quote { return next(i) }
                if c == "\n", !multiline { return i }
                i = next(i)
            }
            return u.endIndex
        }

        private func tripleEnd(from start: Index, quote: Unicode.Scalar) -> Index {
            var i = next(start, 3)
            while i < u.endIndex {
                let c = u[i]
                if c == "\\" { i = next(i, 2); continue }
                if c == quote, peek(i, 1) == quote, peek(i, 2) == quote { return next(i, 3) }
                i = next(i)
            }
            return u.endIndex
        }

        private func numberEnd(from start: Index) -> Index {
            var i = start
            if u[i] == "0", let p = peek(i, 1), "xXbBoO".unicodeScalars.contains(p) {
                i = next(i, 2)
                while let c = at(i), Self.isDigit(c) || c == "_" || (c.value | 32 >= 97 && c.value | 32 <= 102) {
                    i = next(i)
                }
                return i
            }
            while let c = at(i), Self.isDigit(c) || c == "_" { i = next(i) }
            if at(i) == ".", let d = peek(i, 1), Self.isDigit(d) {
                i = next(i)
                while let c = at(i), Self.isDigit(c) || c == "_" { i = next(i) }
            }
            if let e = at(i), e == "e" || e == "E" {
                var j = next(i)
                if let s = at(j), s == "+" || s == "-" { j = next(j) }
                if let d = at(j), Self.isDigit(d) {
                    i = j
                    while let c = at(i), Self.isDigit(c) || c == "_" { i = next(i) }
                }
            }
            return i
        }
    }
}
