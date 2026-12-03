import Foundation

/// The credential rules of 10A.5: never type passwords, card numbers or verification codes, and
/// never show such codes to the model.
public enum CredentialFilter {
    /// Labels and identifiers of fields Autopilot never types into.
    static let credentialWords = [
        "password", "passwort", "mot de passe", "contrasena", "passcode", "passphrase", "pin", "card", "card number",
        "credit card", "debit card", "cvv", "cvc", "csc", "security code", "verification code", "verification",
        "one-time code", "one time code", "otp", "2fa", "two-factor", "two factor", "authenticator", "auth code",
        "iban", "routing number", "account number", "social security", "ssn", "secret", "token", "api key",
    ]

    /// True for a secure text field, or a field whose label, identifier or placeholder names a
    /// credential.
    public static func isCredentialField(role: String, subrole: String?, label: String, identifier: String?,
                                         placeholder: String? = nil) -> Bool {
        if subrole == "AXSecureTextField" || role == "AXSecureTextField" { return true }
        let text = AXClassifier.normalise([label, AXClassifier.splitCamel(identifier ?? ""), placeholder ?? ""]
            .joined(separator: " "))
        return AXClassifier.firstMatch(in: text, of: credentialWords.map { AXClassifier.normalise($0) }) != nil
    }

    /// True when `value` itself looks like a credential Autopilot must not type: a card number
    /// (13 to 19 digits passing the Luhn check, spaces and dashes allowed) or a bare 4 to 8 digit
    /// code.
    public static func looksLikeCredentialValue(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.filter(\.isNumber)
        let onlyDigitsAndSeparators = trimmed.allSatisfy { $0.isNumber || $0 == " " || $0 == "-" }
        if onlyDigitsAndSeparators, (13...19).contains(digits.count), luhn(digits) { return true }
        if trimmed.allSatisfy(\.isNumber), (4...8).contains(trimmed.count) { return true }
        return false
    }

    // MARK: Output redaction

    private static let codeContext = #"(?i)\b(code|verification|verify|one[- ]time|otp|passcode|2fa|two[- ]factor|security|pin|login|sign[- ]in|authenticat)"#
    /// A 4 to 8 digit run (optionally split once by a space or dash, "123 456") within 40
    /// characters after or 25 before a code word.
    private static let codeAfterWord = try! NSRegularExpression(
        pattern: codeContext + #"[^\n]{0,40}?(?<![\d])(\d{3,4}[ -]?\d{3,4}|\d{4,8})(?![\d])"#)
    private static let codeBeforeWord = try! NSRegularExpression(
        pattern: #"(?<![\d])(\d{3,4}[ -]?\d{3,4}|\d{4,8})(?![\d])[^\n]{0,25}?"# + codeContext)
    private static let cardRun = try! NSRegularExpression(pattern: #"(?<![\d])(?:\d[ -]?){12,18}\d(?![\d])"#)

    /// Replaces verification codes next to words such as "code" or "verification" with
    /// `[code hidden]`, and Luhn-valid card numbers with `[card number hidden]`, before the
    /// model or the log sees the text.
    public static func redact(_ text: String) -> String {
        var out = text
        out = replace(cardRun, in: out, group: 0) { match in
            luhn(match.filter(\.isNumber)) ? "[card number hidden]" : nil
        }
        out = replace(codeAfterWord, in: out, group: 2) { _ in "[code hidden]" }
        out = replace(codeBeforeWord, in: out, group: 1) { _ in "[code hidden]" }
        out = replace(privateKeyBlock, in: out, group: 0) { _ in "[private key hidden]" }
        out = replace(apiKey, in: out, group: 0) { _ in "[key hidden]" }
        out = replace(iban, in: out, group: 0) { ibanValid($0) ? "[IBAN hidden]" : nil }
        return out
    }

    // PRD 8.7 redaction, phase 2b: IBANs (mod-97 checked), API-key shapes, private-key blocks.
    private static let iban = try! NSRegularExpression(pattern: #"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,4})?\b"#)
    private static let apiKey = try! NSRegularExpression(pattern:
        #"\b(?:sk-(?:ant-)?[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9]{36,}|xox[abprs]-[A-Za-z0-9-]{10,}|AIza[0-9A-Za-z_-]{35})"#)
    private static let privateKeyBlock = try! NSRegularExpression(
        pattern: #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#)

    static func ibanValid(_ raw: String) -> Bool {
        let s = raw.replacingOccurrences(of: " ", with: "")
        guard (15...34).contains(s.count) else { return false }
        var remainder = 0
        for ch in s.dropFirst(4) + s.prefix(4) {
            guard let v = ch.isNumber ? Int(String(ch)) : ch.asciiValue.map({ Int($0) - 55 }), v >= 0, v < 36 else { return false }
            for d in String(v) { remainder = (remainder * 10 + Int(String(d))!) % 97 }
        }
        return remainder == 1
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, group: Int,
                                with replacement: (String) -> String?) -> String {
        var result = text
        // Repeat so overlapping candidates are all handled; each pass shortens nothing else.
        for _ in 0..<8 {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            var changed = false
            for match in matches.reversed() {
                let range = match.range(at: group)
                guard range.location != NSNotFound else { continue }
                let found = ns.substring(with: range)
                if let new = replacement(found), new != found {
                    result = (result as NSString).replacingCharacters(in: range, with: new)
                    changed = true
                }
            }
            if !changed { break }
        }
        return result
    }

    static func luhn(_ digits: String) -> Bool {
        let values = digits.compactMap(\.wholeNumberValue)
        guard values.count == digits.count, values.count >= 12 else { return false }
        var sum = 0
        for (i, d) in values.reversed().enumerated() {
            if i % 2 == 1 {
                let doubled = d * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += d
            }
        }
        return sum % 10 == 0
    }
}
