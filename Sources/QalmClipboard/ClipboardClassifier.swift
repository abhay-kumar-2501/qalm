import Foundation
import QalmCore

/// Assigns a flavour to captured content (design spec 6.2). Pure apart from the injected
/// file-existence check used by the path rule.
enum ClipboardClassifier {
    struct Result: Equatable, Sendable {
        var flavor: ClipboardFlavor
        var language: String?
    }

    static let maxJSONBytes = 256 * 1024
    /// Strings longer than this skip the detector-based rules (they are never one value).
    static let maxDetectorLength = 512

    /// - Parameters:
    ///   - kind: the pasteboard kind.
    ///   - preview: the collapsed preview (used when `plain` is nil).
    ///   - plain: the full text of a text item.
    ///   - fileExists: the path rule's existence check (tilde already expanded).
    static func classify(kind: ClipboardItem.Kind, preview: String, plain: String?,
                         fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Result {
        switch kind {
        case .richText: return Result(flavor: .richText)
        case .image: return Result(flavor: .image)
        case .files: return Result(flavor: .files)
        case .text: break
        }
        let full = plain ?? preview
        let text = full.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return Result(flavor: .text) }

        if text.count <= ColorParsing.maxLength, ColorParsing.parse(text) != nil { return Result(flavor: .color) }
        if isLink(text) { return Result(flavor: .link) }
        if let detected = detectedValue(text) { return Result(flavor: detected) }
        if let language = codeLanguage(text) { return Result(flavor: .code, language: language) }
        if isNumber(text) { return Result(flavor: .number) }
        if isPath(text, fileExists: fileExists) { return Result(flavor: .path) }
        return Result(flavor: .text)
    }

    // MARK: Link

    /// An `http(s)` URL with a host, or `mailto:` with an address; the whole string, no spaces.
    static func isLink(_ text: String) -> Bool {
        guard !text.contains(where: { $0.isWhitespace }) else { return false }
        let lower = text.lowercased()
        if lower.hasPrefix("mailto:") { return text.count > 7 && text.contains("@") }
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://"),
              let url = URL(string: text), let host = url.host, !host.isEmpty else { return false }
        return host.contains(".") || host == "localhost" || host.allSatisfy { $0.isNumber || $0 == "." || $0 == ":" }
    }

    // MARK: Email and phone

    /// `NSDataDetector` with a match covering the whole string.
    static func detectedValue(_ text: String) -> ClipboardFlavor? {
        guard text.count <= maxDetectorLength, !text.contains("\n"),
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue
                                                     | NSTextCheckingResult.CheckingType.phoneNumber.rawValue) else { return nil }
        let whole = NSRange(text.startIndex..., in: text)
        guard let match = detector.firstMatch(in: text, options: [], range: whole), match.range == whole else { return nil }
        if match.resultType == .phoneNumber {
            // A phone number has at least seven digits; "2024" and "3.14" are numbers.
            return text.filter(\.isNumber).count >= 7 ? .phone : nil
        }
        if match.resultType == .link, match.url?.scheme?.lowercased() == "mailto" { return .email }
        return nil
    }

    // MARK: Code

    static let keywords: Set<String> = [
        "func", "let", "var", "const", "def", "class", "struct", "enum", "return", "import", "if", "else",
        "elif", "for", "while", "fn", "pub", "impl", "function", "package", "select", "from", "where",
        "include", "int", "void", "public", "private", "static", "async", "await", "guard", "switch",
        "case", "lambda", "nil", "null", "none", "true", "false", "self", "this", "new", "try", "catch",
        "echo", "fi", "then", "done", "interface", "extension", "protocol", "export", "mut", "use",
    ]

    static let codePunctuation: Set<Character> = ["{", "}", "(", ")", ";", "=", "<", ">"]

    /// The language when `text` is code by the spec's rules: two or more lines and one of a
    /// shebang, valid JSON (≤ 256 KB), two keyword hits with punctuation density over 6 %, or
    /// consistent leading indentation. Single-line JSON objects count too.
    static func codeLanguage(_ text: String) -> String? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if let first = text.first, first == "{" || first == "[", isJSON(text) { return "json" }
        guard lines.count >= 2 else { return nil }
        let guess = { CodeTint.guessLanguage(text) }
        if text.hasPrefix("#!") { return guess() ?? "shell" }
        let hits = keywordHits(text)
        let density = punctuationDensity(text)
        if hits >= 2 && density > 0.06 { return guess() ?? "code" }
        if hasConsistentIndentation(lines), hits >= 1 || density > 0.03 { return guess() ?? "code" }
        return nil
    }

    static func isJSON(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, let last = trimmed.last,
              (first == "{" && last == "}") || (first == "[" && last == "]"),
              trimmed.utf8.count <= maxJSONBytes, let data = trimmed.data(using: .utf8) else { return false }
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        // `[1]` or `{}` alone is not worth calling code.
        if let array = object as? [Any] { return !array.isEmpty && (array.count > 1 || trimmed.contains("\"")) }
        if let dict = object as? [String: Any] { return !dict.isEmpty }
        return false
    }

    static func keywordHits(_ text: String) -> Int {
        var hits = 0
        var word = ""
        func flush() {
            if !word.isEmpty, keywords.contains(word.lowercased()) { hits += 1 }
            word = ""
        }
        for ch in text {
            if ch.isLetter || ch == "_" { word.append(ch) } else { flush() }
        }
        flush()
        return hits
    }

    static func punctuationDensity(_ text: String) -> Double {
        var punctuation = 0, visible = 0
        for ch in text where !ch.isWhitespace {
            visible += 1
            if codePunctuation.contains(ch) { punctuation += 1 }
        }
        return visible == 0 ? 0 : Double(punctuation) / Double(visible)
    }

    /// At least two indented lines and one flush line; every indent uses one character kind,
    /// spaces in multiples of two.
    static func hasConsistentIndentation(_ lines: [Substring]) -> Bool {
        var indented = 0, flush = 0
        for line in lines where !line.allSatisfy(\.isWhitespace) {
            let lead = line.prefix { $0 == " " || $0 == "\t" }
            if lead.isEmpty { flush += 1; continue }
            let tabs = lead.allSatisfy { $0 == "\t" }
            let spaces = lead.allSatisfy { $0 == " " }
            guard tabs || (spaces && lead.count % 2 == 0) else { return false }
            indented += 1
        }
        return indented >= 2 && flush >= 1
    }

    // MARK: Number

    /// A number with optional sign, currency symbol, grouping separators, decimals, exponent
    /// and a short unit suffix ("1,234.5", "-3e8", "€12", "42 kg", "75%").
    static func isNumber(_ text: String) -> Bool {
        guard text.count <= 40 else { return false }
        let pattern = #"^[+\-−]?[$€£¥₹]?\s?(\d{1,3}([,_  ']\d{3})+|\d+)([.,]\d+)?([eE][+-]?\d+)?\s?([A-Za-zµ°%]{1,5}(/[A-Za-z]{1,3})?)?$"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    // MARK: Path

    static func isPath(_ text: String, fileExists: (String) -> Bool) -> Bool {
        guard text.count <= 1024, !text.contains("\n"), text.hasPrefix("/") || text.hasPrefix("~/") else { return false }
        return fileExists(expandedPath(text))
    }

    static func expandedPath(_ text: String) -> String { (text as NSString).expandingTildeInPath }
}
