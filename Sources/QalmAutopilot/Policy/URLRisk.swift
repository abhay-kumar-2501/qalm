import Foundation
import QalmCore

/// The `urls_open` rule of §6.7, for every URL in a call's input: once a task holds private data
/// or has read untrusted content, a URL can carry that data off the Mac just by being opened.
/// Such a URL asks, showing the full address, and no grant covers it, when it goes to a site the
/// user never named, or (whatever the site) when it holds a value the task read, a long path, an
/// encoded-looking host or path, a query or fragment, a user name, or a scheme other than http(s).
/// Redirects cannot be seen before a page opens; §6.7 leaves them to the Phase 3 web runtime.
public enum URLRisk {
    /// Input keys whose whole value is one address.
    static let addressKeys: Set<String> = ["url", "urls", "link", "links", "href", "uri", "address"]

    private static let urlRegex = try! NSRegularExpression(
        pattern: #"\b[a-z][a-z0-9+.-]{1,30}://[^\s<>"'`]+|\b(?:mailto|sms|tel|data|javascript|facetime|facetime-audio|imessage|callto|skype|x-apple-[a-z.-]+):[^\s<>"'`]+|\bwww\.[^\s<>"'`]+"#,
        options: [.caseInsensitive])

    /// Every URL in `input`: each link inside any string (backslashes read as slashes, as browsers
    /// do), and under an address key also the whole value with tabs and line breaks removed.
    public static func candidates(in input: JSON) -> [String] {
        var out: [String] = []
        func add(_ s: String) { if !s.isEmpty, !out.contains(s) { out.append(s) } }
        func scan(_ text: String) {
            let t = text.replacingOccurrences(of: "\\", with: "/")
            let ns = t as NSString
            for m in urlRegex.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                var u = ns.substring(with: m.range)
                while let last = u.last, ".,;:!?)]}".contains(last) { u.removeLast() }
                add(u.lowercased().hasPrefix("www.") ? "http://" + u : u)
            }
        }
        let pairs = input.objectValue.map { $0.map { ($0.key, $0.value) } } ?? [("", input)]
        for (key, value) in pairs {
            for s in TaintTracker.strings(in: value) {
                scan(s)
                guard addressKeys.contains(key.lowercased()) else { continue }
                let whole = String(String.UnicodeScalarView(s.unicodeScalars.filter { !"\t\r\n".unicodeScalars.contains($0) }))
                    .trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\", with: "/")
                scan(whole)
                if !whole.contains(" "), URL(string: whole)?.scheme != nil { add(whole) }
            }
        }
        return out
    }

    /// True when a URL in `input` (not a file URL) has a query or fragment: the untainted rule.
    public static func hasData(_ input: JSON) -> Bool {
        candidates(in: input).contains { s in
            guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), scheme != "file" else { return false }
            return !(url.query ?? "").isEmpty || !(url.fragment ?? "").isEmpty
        }
    }

    /// For a task that holds private data or untrusted content: each risky URL in `input` with
    /// why it asks, in plain words for the card ("<url>: Why. Why."). Empty when none. `sites` are the registrable domains
    /// the plan pinned or the user approved.
    public static func risks(in input: JSON, taint: TaintTracker, sites: Set<String>) -> [String] {
        candidates(in: input).compactMap { text in
            let why = problems(text, taint: taint, sites: sites)
            return why.isEmpty ? nil : "\(text): \(why.joined(separator: ". "))."
        }
    }

    static func problems(_ text: String, taint: TaintTracker, sites: Set<String>) -> [String] {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return ["The address can't be read clearly"] }
        let host = (url.host(percentEncoded: false) ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if scheme == "file", host.isEmpty || host == "localhost" { return [] }
        var why: [String] = []
        if scheme != "http" && scheme != "https" { why.append("It isn't a normal web address (\(scheme):)") }
        let authority = text.components(separatedBy: "://").dropFirst().first?.split(whereSeparator: { "/?#".contains($0) }).first
        if url.user != nil || url.password != nil || authority?.contains("@") == true {
            why.append("The address hides a name before the site")
        }
        if host.isEmpty {
            if scheme == "http" || scheme == "https" { why.append("The address has no site name") }
        } else {
            let domain = Domains.registrable(host)
            if !taint.isUserDomain(domain), !sites.contains(domain) { why.append("\(domain) isn't a site you mentioned") }
            if let port = url.port, port != (scheme == "https" ? 443 : 80), !taint.isUserHostPort(host, port) {
                why.append("It uses an unusual port (:\(port))")
            }
            let sub = host.split(separator: ".").dropLast(domain.split(separator: ".").count)
            if !host.allSatisfy(\.isASCII) || host.split(separator: ".").contains(where: { $0.hasPrefix("xn--") })
                || sub.contains(where: { $0.count > 20 || looksRandom($0) }) {
                why.append("The site name has an unusual code in it")
            }
        }
        if !(url.query ?? "").isEmpty || !(url.fragment ?? "").isEmpty { why.append("The address carries extra data (after ? or #)") }
        let path = url.path(percentEncoded: false)
        if path.count > 40 { why.append("The address is unusually long") }
        else if path.split(separator: "/").contains(where: { $0.count >= 16 && looksRandom($0) }) { why.append("The address has a long code in it") }
        if let source = decodedForms(text, host: host).lazy.compactMap({ taint.untrustedValueHit(in: $0) }).first {
            why.append("The address contains something this task read (from \(source))")
        }
        return why
    }

    /// The text lowercased, percent-decoded up to three times, and the parsed host, each reduced
    /// to letters and digits, so an encoded or split value still matches.
    static func decodedForms(_ text: String, host: String) -> [String] {
        var forms = [text.lowercased()]
        while forms.count < 4, let d = forms.last?.removingPercentEncoding?.lowercased(), d != forms.last { forms.append(d) }
        forms.append(host)
        return forms.map { String($0.filter { $0.isLetter || $0.isNumber }) }
    }

    /// Hex with digits, or high entropy (over 3.5 bits per character) with digits or mixed case:
    /// what an encoded value looks like, unlike a word or a slug.
    static func looksRandom(_ s: Substring) -> Bool {
        guard s.count >= 12 else { return false }
        let digits = s.contains(where: \.isNumber)
        if digits, s.allSatisfy(\.isHexDigit) { return true }
        return entropy(s) > 3.5 && (digits || (s.contains(where: \.isUppercase) && s.contains(where: \.isLowercase)))
    }

    /// Shannon entropy in bits per character.
    static func entropy(_ s: Substring) -> Double {
        let counts = Dictionary(s.map { ($0, 1) }, uniquingKeysWith: +)
        let n = Double(s.count)
        return counts.values.reduce(0) { $0 - Double($1) / n * log2(Double($1) / n) }
    }
}
