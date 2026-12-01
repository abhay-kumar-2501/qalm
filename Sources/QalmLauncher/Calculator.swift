import Foundation

/// Own recursive-descent expression evaluator (no `NSExpression`).
///
/// Grammar, loosest to tightest:
/// ```
/// expr    = term (("+" | "-") term)*
/// term    = unary (("*" | "/" | "%") unary)*     // "%" is modulo when an operand follows,
///                                                //  otherwise a postfix percent (50% = 0.5)
/// unary   = ("-" | "+") unary | power
/// power   = postfix ("^" unary)?                 // right associative; -2^2 = -4; 2^-1 = 0.5
/// postfix = primary "%"*
/// primary = number | constant | function "(" expr ")" | "(" expr ")"
/// ```
/// Functions: sqrt sin cos tan ln log abs round. Constants: pi, e, and `ans` (the last result,
/// supplied by the caller; without one, `ans` does not parse). Trigonometry uses radians;
/// `log` is base 10. Plain numbers like "42" parse but are not computations.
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
    static func evaluate(_ text: String, ans: Double? = nil) -> Double? {
        guard let result = parse(text, ans: ans), result.isComputation else { return nil }
        return result.value
    }

    /// Display text for a result, or nil when the input is not a computation.
    static func formatted(_ text: String, ans: Double? = nil) -> String? {
        evaluate(text, ans: ans).map(format)
    }

    static func parse(_ text: String, ans: Double? = nil) -> Result? {
        guard text.utf8.count <= maxInputLength, let tokens = tokenize(text), !tokens.isEmpty else { return nil }
        var parser = Parser(tokens: tokens, ans: ans.flatMap { $0.isFinite ? $0 : nil })
        guard let value = parser.parseExpression(depth: 0), parser.atEnd, value.isFinite else { return nil }
        return Result(value: value, isComputation: parser.sawComputation)
    }

    /// Up to 10 decimals, trailing zeros trimmed; scientific notation for very large or small values.
    static func format(_ value: Double) -> String {
        if value == 0 { return "0" }
        let magnitude = abs(value)
        if magnitude >= 1e15 || magnitude < 1e-9 {
            return String(format: "%.10g", value)
        }
        var text = String(format: "%.10f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }

    // MARK: Tokens

    enum Token: Equatable {
        case number(Double)
        case name(String)
        case op(Character)      // + - * / % ^
        case open, close
    }

    static func tokenize(_ text: String) -> [Token]? {
        var tokens: [Token] = []
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isWhitespace { i += 1; continue }
            if ch.isASCII, ch.isNumber || ch == "." {
                var j = i
                var seenDot = false
                while j < chars.count, chars[j].isASCII, chars[j].isNumber || chars[j] == "." {
                    if chars[j] == "." {
                        if seenDot { return nil }
                        seenDot = true
                    }
                    j += 1
                }
                // Optional exponent: e/E followed by digits (with optional sign).
                if j < chars.count, chars[j] == "e" || chars[j] == "E" {
                    var k = j + 1
                    if k < chars.count, chars[k] == "+" || chars[k] == "-" { k += 1 }
                    if k < chars.count, chars[k].isASCII, chars[k].isNumber {
                        while k < chars.count, chars[k].isASCII, chars[k].isNumber { k += 1 }
                        j = k
                    }
                }
                guard let value = Double(String(chars[i..<j])) else { return nil }
                tokens.append(.number(value))
                i = j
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
                guard let right = parseTerm(depth: depth) else { return nil }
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
                sawComputation = true
                let value = pow(base, exponent)
                return value.isFinite ? value : nil
            }
            return base
        }

        private mutating func parsePostfix(depth: Int) -> Double? {
            guard var value = parsePrimary(depth: depth) else { return nil }
            // "50%" is a percent only when no operand follows the sign ("5 % 3" is modulo).
            while case .op("%")? = current, !startsOperand(at: position + 1) {
                position += 1
                sawComputation = true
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
            case .op(let op): return op == "-" || op == "+"
            case .close: return false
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
