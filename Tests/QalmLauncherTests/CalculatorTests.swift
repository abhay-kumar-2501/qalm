import Foundation
import Testing
@testable import QalmLauncher

struct CalculatorTests {
    @Test func specExample() {
        #expect(Calculator.formatted("2^10 + sqrt(16)") == "1028")
    }

    @Test(arguments: [
        ("1+2", 3.0), ("1 + 2 * 3", 7.0), ("(1 + 2) * 3", 9.0), ("10 / 4", 2.5), ("10 - 3 - 2", 5.0),
        ("2^3^2", 512.0), ("-2^2", -4.0), ("2^-1", 0.5), ("-(3 + 4)", -7.0), ("--3 + 1", 4.0),
        ("10 % 3", 1.0), ("50%", 0.5), ("200 * 10%", 20.0), ("abs(-4.5)", 4.5), ("round(2.5)", 3.0),
        ("round(-2.5)", -3.0), ("sqrt(81)", 9.0), ("log(1000)", 3.0), ("ln(e)", 1.0), ("2 * pi", 2 * Double.pi),
        ("1.5e3 + 0", 1500.0), ("3 × 4", 12.0), ("9 ÷ 3", 3.0), (".5 + .5", 1.0),
    ])
    func values(expression: String, expected: Double) throws {
        let value = try #require(Calculator.evaluate(expression))
        #expect(abs(value - expected) < 1e-9)
    }

    @Test func trigUsesRadians() throws {
        #expect(abs(try #require(Calculator.evaluate("sin(pi / 2)")) - 1) < 1e-12)
        #expect(abs(try #require(Calculator.evaluate("cos(0) + 0")) - 1) < 1e-12)
        #expect(abs(try #require(Calculator.evaluate("tan(0) + 1")) - 1) < 1e-12)
    }

    @Test func plainNumbersAndConstantsAreNotCalculations() {
        for text in ["42", "3.14", "pi", "e", "(5)", "-5", "  7  "] {
            #expect(Calculator.evaluate(text) == nil, "\(text)")
        }
        // They still parse; only the "has an operator or function" rule hides them.
        #expect(Calculator.parse("42")?.value == 42)
    }

    @Test(arguments: [
        "", " ", "1 +", "+", "* 2", "1 2", "(1 + 2", "1 + 2)", "()", "sqrt", "sqrt 16", "sqrt()", "foo(2)",
        "1 / 0", "5 % 0", "sqrt(-1)", "ln(0)", "log(-3)", "10^1000", "1..2 + 3", "2 +* 3", "hello", "12 km in mi",
        "2 ^", "abs(", "1 + (2 * (3 + )", "e e + 1", "π π + 1", "💥 + 1",
    ])
    func malformedGivesNothing(text: String) {
        #expect(Calculator.evaluate(text) == nil, "\(text)")
    }

    @Test func formatting() {
        #expect(Calculator.format(1028) == "1028")
        #expect(Calculator.format(0.1 + 0.2) == "0.3")
        #expect(Calculator.format(-0.0) == "0")
        #expect(Calculator.format(2.5) == "2.5")
        #expect(Calculator.format(1.0 / 3.0) == "0.3333333333")
        #expect(Calculator.format(1e20) == "1e+20")
        #expect(Calculator.format(-12.5) == "-12.5")
    }

    /// Like Spotlight: a percent after + or - is a share of the left side, not a plain fraction.
    @Test(arguments: [
        ("100 + 10%", 110.0), ("100 - 10%", 90.0), ("200 * 10%", 20.0), ("50%", 0.5), ("200 / 10%", 2000.0),
        ("100 + -10%", 90.0), ("100 + 10% + 5", 115.0), ("(100 + 10%) * 2", 220.0), ("100 + 2 * 10%", 100.2),
        ("100 + (10%)", 100.1), ("10% + 5", 5.1), ("100 + 10%^2", 100.01), ("10 % 3 + 1", 2.0),
    ])
    func percentAfterPlusOrMinusIsAShareOfTheLeftSide(expression: String, expected: Double) throws {
        let value = try #require(Calculator.evaluate(expression, locale: Locale(identifier: "en_US")))
        #expect(abs(value - expected) < 1e-9, "\(expression)")
    }

    @Test func numbersFollowTheLocale() throws {
        let us = Locale(identifier: "en_US"), de = Locale(identifier: "de_DE")
        #expect(Calculator.evaluate("1,000 + 1", locale: us) == 1001)
        #expect(Calculator.evaluate("1,234.5 * 2", locale: us) == 2469)
        #expect(Calculator.evaluate("1,5 + 1", locale: us) == nil)          // not a US number
        #expect(Calculator.evaluate("1,5 + 1", locale: de) == 2.5)
        #expect(Calculator.evaluate("1.000,5 + 0,5", locale: de) == 1001)
        #expect(Calculator.evaluate("1.5 + 1", locale: de) == 2.5)          // a dot that is not grouping is a decimal point
        #expect(Calculator.evaluate(",5 * 2", locale: de) == 1)
        #expect(Calculator.evaluate("1,5e3 + 0", locale: de) == 1500)
        #expect(Calculator.evaluate("sqrt(2,25)", locale: de) == 1.5)
        #expect(Calculator.evaluate("1,5,3 + 1", locale: de) == nil)
        #expect(Calculator.format(2.5, locale: de) == "2,5")
        #expect(Calculator.format(2.5, locale: us) == "2.5")
        #expect(Calculator.format(1.5e20, locale: de) == "1,5e+20")
        #expect(Calculator.formatted("1,5 * 3", locale: de) == "4,5")
    }

    @Test func indianGroupingIsRead() {
        let india = Locale(identifier: "en_IN")
        #expect(Calculator.evaluate("1,00,000 + 1", locale: india) == 100_001)
        #expect(Calculator.evaluate("12,34,567.5 * 2", locale: india) == 2_469_135)
        #expect(Calculator.evaluate("1,00,000 + 1", locale: Locale(identifier: "en_US")) == 100_001)
        #expect(Calculator.evaluate("1,00 + 1", locale: india) == nil)        // not a grouping
    }

    @Test(arguments: [
        "2024-12-03", "2024.12.03", "03.12.2024", "3.12.2024", "12-03-2024", " 2024-12-03 ",
        "555-123-4567", "+1-555-123-4567", "1-800-555-0199", "+1 555 123 4567", "(555) 123-4567", "020 7946 0958",
        "555.123.4567",
    ])
    func datesAndPhoneNumbersAreNotSums(text: String) {
        #expect(Calculator.evaluate(text, locale: Locale(identifier: "en_US")) == nil, "\(text)")
        #expect(Calculator.evaluate(text, locale: Locale(identifier: "de_DE")) == nil, "\(text)")
    }

    @Test(arguments: [("2024-12", 2012.0), ("10-3", 7.0), ("10-3-2", 5.0), ("2024 - 12 - 3", 2009.0), ("1/2/4", 0.125),
                      ("555-1234", -679.0), ("5000-1200-800", 3000.0), ("1000/10/10", 10.0), ("2024/12/03", 2024.0 / 12.0 / 3.0),
                      ("2024-13-40", 1971.0), ("1000-200-30", 770.0)])
    func shortSubtractionsStaySums(text: String, expected: Double) throws {
        let value = try #require(Calculator.evaluate(text, locale: Locale(identifier: "en_US")), "\(text)")
        #expect(abs(value - expected) < 1e-9, "\(text)")
    }

    @Test func tooLongOrTooDeepIsRejectedWithoutCrashing() {
        #expect(Calculator.evaluate(String(repeating: "1+", count: 200) + "1") == nil)   // over the length cap
        let deep = String(repeating: "(", count: 100) + "1" + String(repeating: ")", count: 100) + "+1"
        #expect(Calculator.evaluate(deep) == nil)
        #expect(Calculator.evaluate(String(repeating: "-", count: 150) + "1+1") == nil)
        let ok = String(repeating: "(", count: 20) + "1" + String(repeating: ")", count: 20) + "+1"
        #expect(Calculator.evaluate(ok) == 2)
    }

    /// Acceptance 4: malformed input never crashes (10,000 random strings), and anything that
    /// does produce a value gives a finite one.
    @Test func fuzz10000RandomStrings() {
        var rng = SplitMix64(seed: 0xC0FFEE)
        let alphabet = Array("0123456789+-*/^%().  eEpi sqrtsincoablnghdπ×÷−,;:xyz\"\\\n\t🙂é")
        let fragments = ["sqrt(", "sin(", "cos(", "tan(", "ln(", "log(", "abs(", "round(", "pi", "e", "1e", "1e-", "..", "%%", "^^", "))", "(("]
        var computed = 0
        for _ in 0..<10_000 {
            var text = ""
            for _ in 0..<Int(rng.next() % 40) {
                if rng.next() % 5 == 0 {
                    text += fragments[Int(rng.next() % UInt64(fragments.count))]
                } else {
                    text.append(alphabet[Int(rng.next() % UInt64(alphabet.count))])
                }
            }
            if let value = Calculator.evaluate(text) {
                #expect(value.isFinite)
                computed += 1
            }
            _ = UnitConverter.convert(text)   // the units parser faces the same input
        }
        #expect(computed >= 0)
    }

    @Test func fuzzOfValidExpressionsAgreesWithDirectEvaluation() throws {
        var rng = SplitMix64(seed: 42)
        for _ in 0..<500 {
            let a = Int(rng.next() % 90) + 1, b = Int(rng.next() % 90) + 1, c = Int(rng.next() % 90) + 1
            let value = try #require(Calculator.evaluate("\(a) + \(b) * \(c) - (\(a) - \(b)) / \(c)"))
            let expected = Double(a) + Double(b) * Double(c) - (Double(a) - Double(b)) / Double(c)
            #expect(abs(value - expected) < 1e-9)
        }
    }
}

/// Deterministic generator so a fuzz failure is reproducible.
struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
