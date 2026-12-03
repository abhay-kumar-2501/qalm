import Foundation

/// Own recursive-descent expression evaluator (no `NSExpression`).
///
/// Grammar, loosest to tightest:
/// ```
/// expr    = term (("+" | "-") term)*
/// term    = unary (("*" | "/" | "%") unary)*     // "%" is modulo when an operand follows,
///                                                //  otherwise a postfix percent (50% = 0.5)
///                                                // "a + b%" and "a - b%" add or take b percent
///                                                //  of a, like Spotlight: 100 + 10% = 110
/// unary   = ("-" | "+") unary | power
/// power   = postfix ("^" unary)?                 // right associative; -2^2 = -4; 2^-1 = 0.5
/// postfix = primary "%"*
/// primary = number | constant | function "(" expr ")" | "(" expr ")"
/// ```
/// Functions: sqrt sin cos tan ln log abs round. Constants: pi, e, and `ans` (the last result,
/// supplied by the caller; without one, `ans` does not parse). Trigonometry uses radians;
/// `log` is base 10. Plain numbers like "42" parse but are not computations.
/// Numbers are read and written with the locale's decimal separator (`LocaleNumber`).
enum Calculator {
    struct Result: Equatable {
        let value: Double
        /// True when the input contains a binary operator, a percent or a function call.
        let isComputation: Bool
    }

    static let maxInputLength = 200
    static let maxDepth = 64

    /// The value when the whole input parses, is finite and is a real computation.
    /// Anything else, including malformed text, returns nil.
    /// Dates and phone numbers are not computations, though their dashes read as minus signs.
    static func evaluate(_ text: String, ans: Double? = nil, locale: Locale = .autoupdatingCurrent) -> Double? {
        guard !looksLikeDateOrPhone(text), let result = parse(text, ans: ans, locale: locale),
              result.isComputation else { return nil }
        return result.value
    }

    /// Display text for a result, or nil when the input is not a computation.
    static func formatted(_ text: String, ans: Double? = nil, locale: Locale = .autoupdatingCurrent) -> String? {
        evaluate(text, ans: ans, locale: locale).map { format($0, locale: locale) }
    }

    static func parse(_ text: String, ans: Double? = nil, locale: Locale = .autoupdatingCurrent) -> Result? {
        guard text.utf8.count <= maxInputLength, let tokens = tokenize(text, locale: locale), !tokens.isEmpty else { return nil }
        var parser = Parser(tokens: tokens, ans: ans.flatMap { $0.isFinite ? $0 : nil })
        guard let value = parser.parseExpression(depth: 0), parser.atEnd, value.isFinite else { return nil }
        return Result(value: value, isComputation: parser.sawComputation)
    }

    /// Up to 10 decimals, trailing zeros trimmed; scientific notation for very large or small values.
    /// The decimal separator follows `locale` ("2,5" in Germany).
    static func format(_ value: Double, locale: Locale = .autoupdatingCurrent) -> String {
        if value == 0 { return "0" }
        let magnitude = abs(value)
        if magnitude >= 1e15 || magnitude < 1e-9 {
            return LocaleNumber.localize(String(format: "%.10g", value), locale: locale)
        }
        var text = String(format: "%.10f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : LocaleNumber.localize(text, locale: locale)
    }

    /// A date written with "-" or "." and a plausible month and day ("2024-12-03", "03.12.2024",
    /// "12-03-2024"), or a phone-shaped number: a leading "+" with seven or more digits
    /// ("+1-555-123-4567"), or digit groups of exactly 3-3-4 or 1-3-3-4 joined by "-" or "."
    /// ("555-123-4567", "1-800-555-0199"). Everything else stays a sum: "2024-12", "10-3-2",
    /// "5000-1200-800", "1000/10/10". Phone numbers with spaces or brackets never parse as sums.
    static func looksLikeDateOrPhone(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        func isDigits(_ part: Substring) -> Bool { !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } }
        func number(_ part: Substring) -> Int { Int(part) ?? 0 }
        func isMonth(_ part: Substring) -> Bool { part.count <= 2 && (1...12).contains(number(part)) }
        func isDay(_ part: Substring) -> Bool { part.count <= 2 && (1...31).contains(number(part)) }
        for separator in ["-", "."] as [Character] {
            let parts = trimmed.split(separator: separator, omittingEmptySubsequences: false)
            guard parts.count == 3, parts.allSatisfy(isDigits) else { continue }
            let (first, middle, last) = (parts[0], parts[1], parts[2])
            if first.count == 4, isMonth(middle), isDay(last) { return true }              // 2024-12-03
            if last.count == 4, (isDay(first) && isMonth(middle)) || (isMonth(first) && isDay(middle)) {
                return true                                                                 // 03.12.2024, 12-03-2024
            }
        }
        if trimmed.hasPrefix("+") {
            let groups = trimmed.dropFirst().split(whereSeparator: { $0 == "-" || $0 == " " || $0 == "." })
            if groups.count >= 2, groups.allSatisfy(isDigits), groups.reduce(0, { $0 + $1.count }) >= 7 { return true }
        }
        for separator in ["-", "."] as [Character] {
            let lengths = trimmed.split(separator: separator, omittingEmptySubsequences: false).map { isDigits($0) ? $0.count : -1 }
            if lengths == [3, 3, 4] || lengths == [1, 3, 3, 4] { return true }
        }
        return false
    }

    // MARK: Tokens

    enum Token: Equatable {
        case number(Double)
        case name(String)
        case op(Character)      // + - * / % ^
        case open, close
    }

    static func tokenize(_ text: String, locale: Locale = .autoupdatingCurrent) -> [Token]? {
        var tokens: [Token] = []
        let chars = Array(text)
        let decimal = LocaleNumber.separators(locale).decimal
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isWhitespace { i += 1; continue }
            if ch.isASCII, ch.isNumber || ch == "." || ch == decimal {
                guard let (value, end) = LocaleNumber.scan(chars, from: i, locale: locale) else { return nil }
                tokens.append(.number(value))
                i = end
                continue
            }
            if ch.isLetter {
                var j = i
                while j < chars.count, chars[j].isLetter { j += 1 }
                tokens.append(.name(String(chars[i..<j]).lowercased()))
                i = j
                continue
            }
            switch ch {
            case "+", "-", "*", "/", "%", "^": tokens.append(.op(ch))
            case "×", "·": tokens.append(.op("*"))
            case "÷": tokens.append(.op("/"))
            case "−": tokens.append(.op("-"))
            case "(": tokens.append(.open)
            case ")": tokens.append(.close)
            default: return nil
            }
            i += 1
        }
        return tokens
    }

    // MARK: Parser

    private struct Parser {
        let tokens: [Token]
        let ans: Double?
        var position = 0
        var sawComputation = false
        /// Whether the operand just parsed ended in a percent sign with nothing applied after it
        /// ("10%", "-10%", not "2 * 10%" or "10%^2"): "a + b%" then means a plus b percent of a.
        private var operandIsPercent = false

        init(tokens: [Token], ans: Double?) {
            self.tokens = tokens
            self.ans = ans
        }

        var atEnd: Bool { position >= tokens.count }
        private var current: Token? { position < tokens.count ? tokens[position] : nil }

        mutating func parseExpression(depth: Int) -> Double? {
            guard depth < Calculator.maxDepth, var left = parseTerm(depth: depth) else { return nil }
            while case .op(let op)? = current, op == "+" || op == "-" {
                position += 1
                guard var right = parseTerm(depth: depth) else { return nil }
                if operandIsPercent { right *= left }
                sawComputation = true
                left = op == "+" ? left + right : left - right
                if !left.isFinite { return nil }
            }
            return left
        }

        private mutating func parseTerm(depth: Int) -> Double? {
            guard var left = parseUnary(depth: depth) else { return nil }
            while case .op(let op)? = current, op == "*" || op == "/" || op == "%" {
                position += 1
                guard let right = parseUnary(depth: depth) else { return nil }
                operandIsPercent = false
                sawComputation = true
                switch op {
                case "*":
                    left *= right
                case "/":
                    guard right != 0 else { return nil }
                    left /= right
                default:
                    guard right != 0 else { return nil }
                    left = left.truncatingRemainder(dividingBy: right)
                }
                if !left.isFinite { return nil }
            }
            return left
        }

        private mutating func parseUnary(depth: Int) -> Double? {
            guard depth < Calculator.maxDepth else { return nil }
            if case .op(let op)? = current, op == "-" || op == "+" {
                position += 1
                guard let value = parseUnary(depth: depth + 1) else { return nil }
                return op == "-" ? -value : value
            }
            return parsePower(depth: depth)
        }

        private mutating func parsePower(depth: Int) -> Double? {
            guard let base = parsePostfix(depth: depth) else { return nil }
            if case .op("^")? = current {
                position += 1
                guard let exponent = parseUnary(depth: depth + 1) else { return nil }
                operandIsPercent = false
                sawComputation = true
                let value = pow(base, exponent)
                return value.isFinite ? value : nil
            }
            return base
        }

        private mutating func parsePostfix(depth: Int) -> Double? {
            guard var value = parsePrimary(depth: depth) else { return nil }
            operandIsPercent = false
            // "50%" is a percent only when no operand follows the sign ("5 % 3" is modulo).
            while case .op("%")? = current, !startsOperand(at: position + 1) {
                position += 1
                sawComputation = true
                operandIsPercent = true
                value /= 100
            }
            return value
        }

        private mutating func parsePrimary(depth: Int) -> Double? {
            guard let token = current else { return nil }
            switch token {
            case .number(let value):
                position += 1
                return value
            case .open:
                position += 1
                guard let value = parseExpression(depth: depth + 1), case .close? = current else { return nil }
                position += 1
                return value
            case .name(let name):
                position += 1
                switch name {
                case "pi", "π": return Double.pi
                case "e": return M_E
                case "ans": return ans
                default:
                    guard let function = Calculator.functions[name], case .open? = current else { return nil }
                    position += 1
                    guard let argument = parseExpression(depth: depth + 1), case .close? = current else { return nil }
                    position += 1
                    sawComputation = true
                    let value = function(argument)
                    return value.isFinite ? value : nil
                }
            case .op, .close:
                return nil
            }
        }

        /// Whether a token that can begin an operand sits at `index`.
        private func startsOperand(at index: Int) -> Bool {
            guard index < tokens.count else { return false }
            switch tokens[index] {
            case .number, .name, .open: return true
            // "10% + 5" is ten percent plus five, not 10 modulo +5: a sign after "%" is the next
            // operator, so "%" followed by "+" or "-" is a percent.
            case .op, .close: return false
            }
        }
    }

    static let functions: [String: @Sendable (Double) -> Double] = [
        "sqrt": { $0.squareRoot() },
        "sin": { sin($0) },
        "cos": { cos($0) },
        "tan": { tan($0) },
        "ln": { log($0) },
        "log": { log10($0) },
        "abs": { abs($0) },
        "round": { $0.rounded(.toNearestOrAwayFromZero) },
    ]
}

/// Reads and writes numbers with a locale's separators, shared by the calculator, units and currency.
/// Only "." and "," are read as separators; a locale that groups with spaces or apostrophes reads
/// plain digits. "." is always accepted as a decimal point when it is not a group separator.
enum LocaleNumber {
    static func separators(_ locale: Locale) -> (decimal: Character, group: Character?) {
        let decimal: Character = locale.decimalSeparator == "," ? "," : "."
        let group = locale.groupingSeparator.flatMap(\.first)
        return (decimal, group == "," || group == "." ? (group == decimal ? nil : group) : nil)
    }

    /// An unsigned number starting at `start`: digits, group separators each followed by exactly
    /// three digits ("1,000" in the US, "1.000" in Germany) or by two digits and another group
    /// separator (Indian grouping, "1,00,000"), one decimal separator, and an exponent
    /// when digits follow the "e". nil when no digit is there or the number is malformed ("1..2").
    static func scan(_ chars: [Character], from start: Int, locale: Locale) -> (value: Double, end: Int)? {
        let (decimal, group) = separators(locale)
        func isDigit(_ k: Int) -> Bool { k < chars.count && chars[k].isASCII && chars[k].isNumber }
        var text = ""
        var i = start
        var sawDigit = false, sawDecimal = false
        while i < chars.count {
            let ch = chars[i]
            if isDigit(i) {
                text.append(ch); sawDigit = true; i += 1
            } else if ch == group, sawDigit, !sawDecimal, isDigit(i + 1), isDigit(i + 2),
                      (isDigit(i + 3) && !isDigit(i + 4))                      // 1,000
                        || (!isDigit(i + 3) && i + 3 < chars.count && chars[i + 3] == group) {   // 1,00,000 (Indian)
                i += 1
            } else if ch == decimal || ch == "." {
                if sawDecimal { return nil }
                guard sawDigit || isDigit(i + 1) else { break }
                text.append("."); sawDecimal = true; i += 1
            } else {
                break
            }
        }
        guard sawDigit else { return nil }
        if i < chars.count, chars[i] == "e" || chars[i] == "E" {
            var k = i + 1
            if k < chars.count, chars[k] == "+" || chars[k] == "-" { k += 1 }
            if isDigit(k) {
                while isDigit(k) { k += 1 }
                text += String(chars[i..<k])
                i = k
            }
        }
        guard let value = Double(text), value.isFinite else { return nil }
        return (value, i)
    }

    /// `text` (written with ".") with the locale's decimal separator.
    static func localize(_ text: String, locale: Locale) -> String {
        let decimal = separators(locale).decimal
        return decimal == "." ? text : text.replacingOccurrences(of: ".", with: String(decimal))
    }
}
