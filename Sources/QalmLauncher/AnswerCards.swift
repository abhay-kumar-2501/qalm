import AppKit
import QalmCore

/// Hero answer cards for the calculator and unit conversion (design spec 3.6). Pure builders:
/// the providers keep their titles, scores and Return behaviour and attach these as
/// `preview: .answer(…)`.
enum AnswerCards {
    /// Integers within ±2^53 get hex and binary alternates (beyond that a Double is not exact).
    static let exactIntegerLimit = 9_007_199_254_740_992.0

    // MARK: Calculator

    /// `2^10 + sqrt(16)` → `1028`. `ans` is the value `ans` stood for when the expression used it.
    static func calculator(expression: String, value: Double, ans: Double?, locale: Locale = .current) -> AnswerCard {
        let result = Calculator.format(value)
        var footnotes: [String] = []
        if let ans, usesAns(expression) { footnotes.append("ans = \(Calculator.format(ans))") }
        return AnswerCard(leftValue: expression, leftCaption: "Expression",
                          rightValue: result, rightCaption: "Result",
                          footnotes: footnotes, alternates: calculatorAlternates(value, locale: locale))
    }

    /// True when the expression refers to the previous result.
    static func usesAns(_ expression: String) -> Bool {
        Calculator.tokenize(expression)?.contains(.name("ans")) ?? false
    }

    /// Hex and binary (exact integers only), scientific, spelled out, with thousands separators.
    static func calculatorAlternates(_ value: Double, locale: Locale = .current) -> [CommandFact] {
        guard value.isFinite else { return [] }
        var facts: [CommandFact] = []
        if value == value.rounded(), abs(value) <= exactIntegerLimit {
            let magnitude = UInt64(abs(value))
            let sign = value < 0 ? "-" : ""
            facts.append(CommandFact("Hex", "\(sign)0x\(String(magnitude, radix: 16, uppercase: true))"))
            facts.append(CommandFact("Binary", "\(sign)0b\(String(magnitude, radix: 2))"))
        }
        facts.append(CommandFact("Scientific", scientific(value)))
        if abs(value) < 1e15, let spelled = spelledOut(value, locale: locale) {
            facts.append(CommandFact("Spelled out", spelled))
        }
        if abs(value) >= 1000, let grouped = grouped(value, locale: locale) {
            facts.append(CommandFact("With separators", grouped))
        }
        return facts
    }

    /// `1028` → `1.028e3`. Plain ASCII so it pastes into any calculator or code.
    static func scientific(_ value: Double) -> String {
        if value == 0 { return "0e0" }
        let exponent = Int(floor(log10(abs(value))))
        var mantissa = value / pow(10, Double(exponent))
        // Rounding can carry into the next decade (9.9999999 → 10).
        var exp = exponent
        if abs((mantissa * 1e9).rounded() / 1e9) >= 10 { mantissa /= 10; exp += 1 }
        return "\(Calculator.format((mantissa * 1e9).rounded() / 1e9))e\(exp)"
    }

    static func spelledOut(_ value: Double, locale: Locale) -> String? {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .spellOut
        formatter.maximumFractionDigits = 6
        return formatter.string(from: NSNumber(value: value))
    }

    static func grouped(_ value: Double, locale: Locale) -> String? {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.maximumFractionDigits = 10
        return formatter.string(from: NSNumber(value: value))
    }

    // MARK: Units

    /// `12 km` → `7.456 mi`, long unit names as captions, the inverse rate as the footnote and
    /// up to six other units of the same category as alternates.
    static func units(_ conversion: UnitConverter.Conversion, locale: Locale = .current) -> AnswerCard {
        let from = definition(symbol: conversion.fromSymbol, category: conversion.category)
        let to = definition(symbol: conversion.toSymbol, category: conversion.category)
        var footnotes: [String] = []
        if let from, let to, let inverse = convert(1, from: to, to: from) {
            footnotes.append("1 \(to.symbol) = \(UnitConverter.format(inverse)) \(from.symbol)")
        }
        var alternates: [CommandFact] = []
        if let from {
            for other in UnitConverter.table
            where other.category == conversion.category && other.symbol != conversion.fromSymbol
                && other.symbol != conversion.toSymbol {
                guard alternates.count < 6, let value = convert(conversion.input, from: from, to: other) else { continue }
                alternates.append(CommandFact(longName(other, locale: locale), "\(UnitConverter.format(value)) \(other.symbol)"))
            }
        }
        return AnswerCard(
            leftValue: "\(UnitConverter.format(conversion.input)) \(conversion.fromSymbol)",
            leftCaption: from.map { longName($0, locale: locale) } ?? conversion.fromSymbol,
            rightValue: conversion.resultText,
            rightCaption: to.map { longName($0, locale: locale) } ?? conversion.toSymbol,
            footnotes: footnotes, alternates: alternates)
    }

    static func definition(symbol: String, category: UnitConverter.Category) -> UnitConverter.UnitDef? {
        UnitConverter.table.first { $0.symbol == symbol && $0.category == category }
    }

    static func convert(_ value: Double, from: UnitConverter.UnitDef, to: UnitConverter.UnitDef) -> Double? {
        let output = Measurement(value: value, unit: from.unit).converted(to: to.unit).value
        return output.isFinite ? output : nil
    }

    /// "Kilometers", "Degrees Celsius". `MeasurementFormatter` long style; units it only knows
    /// by symbol (the custom day, week, watt hour, …) fall back to the longest alias.
    static func longName(_ def: UnitConverter.UnitDef, locale: Locale = .current) -> String {
        let formatter = MeasurementFormatter()
        formatter.locale = locale
        formatter.unitStyle = .long
        formatter.unitOptions = .providedUnit
        var name = formatter.string(from: def.unit)
        if name.isEmpty || name == def.unit.symbol || name.count <= 3 {
            name = def.names.filter { $0.allSatisfy { $0.isLetter || $0 == " " } }.max { $0.count < $1.count } ?? def.symbol
        }
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

/// ⇧Return on an answer: copy, hide the bar, bring back the target app and post ⌘V (the same
/// path as emoji paste). Without Accessibility the text stays copied and a notice says so.
@MainActor final class ResultPaster {
    private let keystrokes: any KeystrokePosting
    private let pasteboardGuard: PasteboardGuard
    private let pasteboardName: NSPasteboard.Name
    private let activities: (any ActivityPosting)?
    private let log: Log
    private let delay: Duration

    init(keystrokes: any KeystrokePosting, pasteboardGuard: PasteboardGuard, pasteboardName: NSPasteboard.Name = .general,
         activities: (any ActivityPosting)? = nil, log: Log = Log(), delay: Duration = .milliseconds(80)) {
        self.keystrokes = keystrokes
        self.pasteboardGuard = pasteboardGuard
        self.pasteboardName = pasteboardName
        self.activities = activities
        self.log = log
        self.delay = delay
    }

    /// The ⇧↩ action info the bar looks for.
    static let info = CommandActionInfo(symbol: "doc.on.clipboard", shortcut: ["⇧", "↩"])

    /// A "Paste" secondary for `text`; `then` runs after the copy (history recording).
    func secondary(_ text: String, then: (@MainActor () -> Void)? = nil) -> (title: String, action: CommandAction) {
        ("Paste", { [weak self] context in
            await self?.paste(text, context: context)
            then?()
            return .dismiss
        })
    }

    func paste(_ text: String, context: CommandContext) async {
        Actions.copy(text, guard: pasteboardGuard, to: pasteboardName)
        context.host.hide()
        if let target = context.targetApp, !target.isActive { target.activate() }
        try? await Task.sleep(for: delay)
        do {
            try keystrokes.post(.paste)
        } catch {
            log.error("Could not post the paste keystroke for an answer", category: "launcher")
            NSSound.beep()
            activities?.post(Activity(
                id: "launcher.paste", kind: .notice, lifetime: .transient(seconds: 4),
                glyph: ActivityGlyph(symbol: "doc.on.clipboard", tint: .warning),
                readout: .text("Copied"),
                title: "Copied, not pasted",
                subtitle: "Pasting needs Accessibility access"))
        }
    }
}
