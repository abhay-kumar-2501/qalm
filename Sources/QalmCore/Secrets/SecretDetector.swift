import Foundation

/// What `SecretDetector` found.
public enum SecretKind: String, Sendable, Hashable, CaseIterable {
    case privateKey
    case jwt
    case anthropicKey
    case openAIKey
    case awsAccessKeyID
    case githubToken
    case gitlabToken
    case slackToken
    case googleAPIKey
    case stripeKey
    case npmToken
    case huggingFaceToken
    case pypiToken
    case sendGridKey
    case shopifyToken
    case digitalOceanToken
    case ageSecretKey
    /// A long random-looking token with no known prefix.
    case highEntropyToken

    /// Short, human-readable name ("GitHub token"), used in redaction markers.
    public var label: String {
        switch self {
        case .privateKey: "private key"
        case .jwt: "JSON Web Token"
        case .anthropicKey: "Anthropic API key"
        case .openAIKey: "OpenAI API key"
        case .awsAccessKeyID: "AWS access key ID"
        case .githubToken: "GitHub token"
        case .gitlabToken: "GitLab token"
        case .slackToken: "Slack token"
        case .googleAPIKey: "Google API key"
        case .stripeKey: "Stripe key"
        case .npmToken: "npm token"
        case .huggingFaceToken: "Hugging Face token"
        case .pypiToken: "PyPI token"
        case .sendGridKey: "SendGrid key"
        case .shopifyToken: "Shopify token"
        case .digitalOceanToken: "DigitalOcean token"
        case .ageSecretKey: "age secret key"
        case .highEntropyToken: "token"
        }
    }
}

/// One secret found by `SecretDetector.scan`: what it is and where it sits in the scanned text.
public struct SecretMatch: Sendable, Hashable {
    public let kind: SecretKind
    /// The secret's characters in the string passed to `scan`.
    public let range: Range<String.Index>

    public init(kind: SecretKind, range: Range<String.Index>) {
        self.kind = kind
        self.range = range
    }
}

/// Recognizes credentials in text: well-known API-key prefixes, JWTs, PEM private-key blocks and
/// long high-entropy tokens.
///
/// **Stable seam.** This is the one credential detector in qalm. Clipboard history uses it to
/// skip secrets, `read_clipboard` uses it to redact before anything reaches the model, and
/// Autopilot's credential filter is meant to reuse it later. Keep the API (`scan`, `classify`,
/// `looksSecret`, `redact`, `SecretMatch`, `SecretKind`, `version`) source-compatible: add kinds
/// and patterns, but do not rename or change signatures. Bump `version` whenever the rules
/// change what is detected, so a caller that stored a verdict can tell it is stale.
///
/// Properties every caller can rely on:
/// - Pure and `Sendable`: no state, no I/O, safe on any thread.
/// - Bounded: at most `scanLimit` UTF-8 bytes are examined, in one linear pass for tokens plus
///   one for PEM headers. Per-token work is capped (entropy is measured only on tokens of at
///   most `maxEntropyTokenLength` bytes), so 1 MB costs a few milliseconds.
/// - Leans towards false positives over misses for prefixed keys, and towards precision for
///   unprefixed tokens.
///
/// Deliberate non-matches (tested): ordinary prose, URLs and file paths, UUIDs and pure-hex
/// strings (git SHAs, checksums: too common in a developer's clipboard to treat as secret),
/// camelCase identifiers and long words, and base64 that decodes to prose.
public enum SecretDetector {
    /// Revision of the detection rules. Raised when patterns or thresholds change.
    public static let version = 1
    /// UTF-8 bytes examined per call (1 MiB, the clipboard's largest text item).
    public static let scanLimit = 1 << 20
    /// Unprefixed tokens shorter than this are never called secret.
    public static let minEntropyTokenLength = 32
    /// Unprefixed tokens longer than this (base64 images, minified blobs) are not measured.
    public static let maxEntropyTokenLength = 512
    /// Shannon entropy, bits per character, an unprefixed token must reach.
    static let entropyThreshold = 4.0
    /// Fraction of adjacent character pairs that change class (lower, upper, digit, symbol).
    /// Random tokens sit near 0.6; camelCase words near 0.1 to 0.2.
    static let minTransitionRatio = 0.35

    /// Every secret in `text`, in order and non-overlapping. Only the first `scanLimit` UTF-8
    /// bytes are examined.
    public static func scan(_ text: String) -> [SecretMatch] {
        let found = withScannedBytes(text) { bytes, _ in scan(bytes, stopAtFirst: false) }
        guard !found.isEmpty else { return [] }
        // Offsets fall on ASCII token or PEM boundaries, so they are valid indices. Walk the
        // UTF-8 view once, forwards.
        let utf8 = text.utf8
        var index = utf8.startIndex
        var offset = 0
        func advance(to target: Int) -> String.Index {
            index = utf8.index(index, offsetBy: target - offset)
            offset = target
            return index
        }
        return found.map { match in
            let lower = advance(to: match.range.lowerBound)
            let upper = advance(to: match.range.upperBound)
            return SecretMatch(kind: match.kind, range: lower..<upper)
        }
    }

    /// The first secret found in `text`, or nil.
    public static func classify(_ text: String) -> SecretKind? {
        withScannedBytes(text) { bytes, _ in scan(bytes, stopAtFirst: true).first?.kind }
    }

    /// True when `text` contains anything `classify` recognises.
    public static func looksSecret(_ text: String) -> Bool { classify(text) != nil }

    /// `text` with every secret replaced by a marker such as `[redacted GitHub token]`.
    /// Text past `scanLimit` is dropped (it was not checked) and a note says so.
    public static func redact(_ text: String) -> String {
        withScannedBytes(text) { bytes, truncated in
            let matches = scan(bytes, stopAtFirst: false)
            guard !matches.isEmpty || truncated else { return text }
            var out: [UInt8] = []
            out.reserveCapacity(bytes.count)
            var cursor = 0
            for match in matches {
                out.append(contentsOf: bytes[cursor..<match.range.lowerBound])
                out.append(contentsOf: Array("[redacted \(match.kind.label)]".utf8))
                cursor = match.range.upperBound
            }
            out.append(contentsOf: bytes[cursor..<bytes.count])
            if truncated { out.append(contentsOf: Array("\n[… rest not shown: too long to check for secrets]".utf8)) }
            return String(decoding: out, as: UTF8.self)
        }
    }

    // MARK: Scanning

    struct Match: Equatable {
        var kind: SecretKind
        var range: Range<Int>
    }

    /// Runs `body` on at most `scanLimit` bytes of `text`, cut back to a character boundary.
    private static func withScannedBytes<R>(_ text: String,
                                            _ body: (UnsafeBufferPointer<UInt8>, _ truncated: Bool) -> R) -> R {
        var copy = text
        return copy.withUTF8 { all in
            guard all.count > scanLimit else { return body(all, false) }
            var end = scanLimit
            while end > 0 && all[end] & 0xC0 == 0x80 { end -= 1 }   // not inside a UTF-8 sequence
            return body(UnsafeBufferPointer(rebasing: all[0..<end]), true)
        }
    }

    /// Matches in order, non-overlapping.
    static func scan(_ b: UnsafeBufferPointer<UInt8>, stopAtFirst: Bool) -> [Match] {
        let pem = privateKeyBlocks(b, stopAtFirst: stopAtFirst)
        if stopAtFirst, !pem.isEmpty { return pem }
        var matches: [Match] = []
        // The class table is read once per byte: borrow it once instead of going through the
        // lazy static on every access.
        charClass.withUnsafeBufferPointer { t in
            var pemIndex = 0
            var i = 0
            let n = b.count
            while i < n {
                if t[Int(b[i])] == 0 { i += 1; continue }
                let start = i
                while i < n && t[Int(b[i])] != 0 { i += 1 }
                guard i - start >= minTokenLength else { continue }   // most words stop here
                while pemIndex < pem.count && pem[pemIndex].range.upperBound <= start { pemIndex += 1 }
                if pemIndex < pem.count && pem[pemIndex].range.lowerBound < i { continue }  // inside a PEM block
                if let match = classifyToken(b, start, i, t) {
                    matches.append(match)
                    if stopAtFirst { return }
                }
            }
        }
        if stopAtFirst { return matches }
        guard !pem.isEmpty else { return matches }
        return (matches + pem).sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    // MARK: PEM private keys

    private static let pemBegin = Array("-----BEGIN ".utf8)
    private static let pemEnd = Array("-----END ".utf8)
    private static let pemDashes = Array("-----".utf8)
    private static let privateKeyWords = Array("PRIVATE KEY".utf8)

    /// `-----BEGIN … PRIVATE KEY-----` (RSA, EC, OPENSSH, ENCRYPTED, PGP … BLOCK) through the
    /// matching END line, or to the end of the text when the END line is missing.
    private static func privateKeyBlocks(_ b: UnsafeBufferPointer<UInt8>, stopAtFirst: Bool) -> [Match] {
        var found: [Match] = []
        var from = 0
        while let start = find(pemBegin, in: b, from: from) {
            // The label sits on the BEGIN line; look at most 80 bytes along it.
            var lineEnd = start + pemBegin.count
            while lineEnd < b.count && lineEnd - start < 80 && b[lineEnd] != 0x0A && b[lineEnd] != 0x0D { lineEnd += 1 }
            guard find(privateKeyWords, in: b, from: start, to: lineEnd) != nil else {
                from = start + pemBegin.count
                continue
            }
            var end = b.count
            if let endLine = find(pemEnd, in: b, from: lineEnd) {
                end = find(pemDashes, in: b, from: endLine + pemEnd.count).map { $0 + pemDashes.count } ?? b.count
            }
            found.append(Match(kind: .privateKey, range: start..<end))
            if stopAtFirst { break }
            from = end
        }
        return found
    }

    /// `memmem`: the C library's substring search, much faster than a Swift loop.
    private static func find(_ needle: [UInt8], in b: UnsafeBufferPointer<UInt8>, from: Int, to: Int? = nil) -> Int? {
        let end = min(to ?? b.count, b.count)
        guard from >= 0, end - from >= needle.count, let base = b.baseAddress else { return nil }
        return needle.withUnsafeBufferPointer { n -> Int? in
            guard let nb = n.baseAddress, let hit = memmem(base + from, end - from, nb, n.count) else { return nil }
            return UnsafeRawPointer(base).distance(to: UnsafeRawPointer(hit))
        }
    }

    // MARK: Tokens

    /// The shortest token any rule can match (a Slack prefix plus ten characters).
    private static let minTokenLength = 15
    private typealias Table = UnsafeBufferPointer<UInt8>
    private static let eyJ = Array("eyJ".utf8)

    /// 0 separator, 1 lower, 2 upper, 3 digit, 4 token symbol (- _ . / +).
    private static let charClass: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 256)
        for c in UInt8(ascii: "a")...UInt8(ascii: "z") { t[Int(c)] = 1 }
        for c in UInt8(ascii: "A")...UInt8(ascii: "Z") { t[Int(c)] = 2 }
        for c in UInt8(ascii: "0")...UInt8(ascii: "9") { t[Int(c)] = 3 }
        for c in "-_./+".utf8 { t[Int(c)] = 4 }
        return t
    }()

    private enum Alphabet {
        case alnum, alnumDashUnderscore, alnumUnderscore, alnumDash, alnumDashUnderscoreDot, hex, upperAlnum

        func allows(_ c: UInt8, _ t: Table) -> Bool {
            let cls = t[Int(c)]
            if cls >= 1 && cls <= 3 {
                switch self {
                case .hex: return cls == 3 || (c | 0x20 >= UInt8(ascii: "a") && c | 0x20 <= UInt8(ascii: "f"))
                case .upperAlnum: return cls != 1
                default: return true
                }
            }
            switch self {
            case .alnumDashUnderscore: return c == UInt8(ascii: "-") || c == UInt8(ascii: "_")
            case .alnumUnderscore: return c == UInt8(ascii: "_")
            case .alnumDash: return c == UInt8(ascii: "-")
            case .alnumDashUnderscoreDot: return c == UInt8(ascii: "-") || c == UInt8(ascii: "_") || c == UInt8(ascii: ".")
            case .alnum, .hex, .upperAlnum: return false
            }
        }
    }

    private enum Requirement { case none, digit, upperLowerDigit }

    private struct Rule {
        var prefix: [UInt8]
        var kind: SecretKind
        var minBody: Int
        var alphabet: Alphabet
        var requirement: Requirement = .none

        init(_ prefix: String, _ kind: SecretKind, _ minBody: Int, _ alphabet: Alphabet,
             _ requirement: Requirement = .none) {
            self.prefix = Array(prefix.utf8)
            self.kind = kind
            self.minBody = minBody
            self.alphabet = alphabet
            self.requirement = requirement
        }
    }

    /// Prefix, then a run of at least `minBody` characters from `alphabet`.
    private static let rules: [Rule] = [
        Rule("sk-ant-", .anthropicKey, 20, .alnumDashUnderscore),
        Rule("sk-proj-", .openAIKey, 20, .alnumDashUnderscore, .upperLowerDigit),
        Rule("sk-svcacct-", .openAIKey, 20, .alnumDashUnderscore, .upperLowerDigit),
        Rule("sk-admin-", .openAIKey, 20, .alnumDashUnderscore, .upperLowerDigit),
        Rule("sk-None-", .openAIKey, 20, .alnumDashUnderscore, .upperLowerDigit),
        Rule("sk-", .openAIKey, 32, .alnum, .upperLowerDigit),
        Rule("github_pat_", .githubToken, 22, .alnumUnderscore),
        Rule("ghp_", .githubToken, 30, .alnum),
        Rule("gho_", .githubToken, 30, .alnum),
        Rule("ghu_", .githubToken, 30, .alnum),
        Rule("ghs_", .githubToken, 30, .alnum),
        Rule("ghr_", .githubToken, 30, .alnum),
        Rule("glpat-", .gitlabToken, 20, .alnumDashUnderscore),
        Rule("xoxb-", .slackToken, 10, .alnumDash, .digit),
        Rule("xoxa-", .slackToken, 10, .alnumDash, .digit),
        Rule("xoxp-", .slackToken, 10, .alnumDash, .digit),
        Rule("xoxr-", .slackToken, 10, .alnumDash, .digit),
        Rule("xoxs-", .slackToken, 10, .alnumDash, .digit),
        Rule("xoxe-", .slackToken, 10, .alnumDash, .digit),
        Rule("AIza", .googleAPIKey, 30, .alnumDashUnderscore),
        Rule("sk_live_", .stripeKey, 16, .alnum),
        Rule("rk_live_", .stripeKey, 16, .alnum),
        Rule("pk_live_", .stripeKey, 16, .alnum),
        Rule("sk_test_", .stripeKey, 16, .alnum),
        Rule("rk_test_", .stripeKey, 16, .alnum),
        Rule("whsec_", .stripeKey, 24, .alnum),
        Rule("npm_", .npmToken, 30, .alnum),
        Rule("hf_", .huggingFaceToken, 30, .alnum),
        Rule("pypi-AgEIcHlwaS5vcmc", .pypiToken, 30, .alnumDashUnderscore),
        Rule("SG.", .sendGridKey, 60, .alnumDashUnderscoreDot),
        Rule("shpat_", .shopifyToken, 32, .hex),
        Rule("shpss_", .shopifyToken, 32, .hex),
        Rule("shpca_", .shopifyToken, 32, .hex),
        Rule("shppa_", .shopifyToken, 32, .hex),
        Rule("dop_v1_", .digitalOceanToken, 60, .hex),
        Rule("doo_v1_", .digitalOceanToken, 60, .hex),
        Rule("dor_v1_", .digitalOceanToken, 60, .hex),
        Rule("AGE-SECRET-KEY-1", .ageSecretKey, 50, .upperAlnum),
    ]

    /// AWS access key ID prefixes; the ID is exactly 20 upper-case letters and digits.
    private static let awsPrefixes: Set<[UInt8]> = Set(
        ["AKIA", "ASIA", "ABIA", "ACCA", "AGPA", "AIDA", "AROA", "ANPA"].map { Array($0.utf8) })

    private static func hasPrefix(_ b: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ prefix: [UInt8]) -> Bool {
        guard e - s >= prefix.count else { return false }
        for k in 0..<prefix.count where b[s + k] != prefix[k] { return false }
        return true
    }

    private static func classifyToken(_ b: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int, _ t: Table) -> Match? {
        let s = start
        var e = end
        // Sentence punctuation and path separators at the edges are not part of a key.
        while e > s, b[e - 1] == UInt8(ascii: ".") || b[e - 1] == UInt8(ascii: "/") { e -= 1 }
        let len = e - s
        guard len >= minTokenLength else { return nil }

        let first = b[s]
        if ruleFirstBytes.contains(first) {
            if let kind = matchRule(b, s, e, t) { return Match(kind: kind, range: s..<e) }
        }

        if len == 20, first == UInt8(ascii: "A"), awsPrefixes.contains(Array(UnsafeBufferPointer(rebasing: b[s..<(s + 4)]))),
           (s + 4..<e).allSatisfy({ let c = t[Int(b[$0])]; return c == 2 || c == 3 }) {
            return Match(kind: .awsAccessKeyID, range: s..<e)
        }

        if first == UInt8(ascii: "e"), hasPrefix(b, s, e, eyJ), isJWT(b, s, e, t) {
            return Match(kind: .jwt, range: s..<e)
        }

        if isHighEntropy(b, s, e, t) {
            return Match(kind: .highEntropyToken, range: s..<e)
        }
        return nil
    }

    private static let ruleFirstBytes: Set<UInt8> = Set(rules.map { $0.prefix[0] })

    private static func matchRule(_ b: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ t: Table) -> SecretKind? {
        let len = e - s
        for rule in rules where len >= rule.prefix.count + rule.minBody && hasPrefix(b, s, e, rule.prefix) {
            var j = s + rule.prefix.count
            var lower = false, upper = false, digit = false
            while j < e && rule.alphabet.allows(b[j], t) {
                switch t[Int(b[j])] {
                case 1: lower = true
                case 2: upper = true
                case 3: digit = true
                default: break
                }
                j += 1
            }
            guard j - (s + rule.prefix.count) >= rule.minBody else { continue }
            switch rule.requirement {
            case .none: break
            case .digit: guard digit else { continue }
            case .upperLowerDigit: guard lower && upper && digit else { continue }
            }
            return rule.kind
        }
        return nil
    }

    /// Two, three (JWS) or five (JWE) base64url segments; header (and JWS payload) start "eyJ".
    private static func isJWT(_ b: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ t: Table) -> Bool {
        var segments: [Range<Int>] = []
        var segStart = s
        for i in s...e {
            if i == e || b[i] == UInt8(ascii: ".") {
                segments.append(segStart..<i)
                if segments.count > 5 { return false }
                segStart = i + 1
                continue
            }
            let c = b[i]
            guard t[Int(c)] != 0, c != UInt8(ascii: "/"), c != UInt8(ascii: "+") else { return false }
        }
        guard segments[0].count >= 10 else { return false }
        switch segments.count {
        case 2, 3:
            return segments[1].count >= 10 && hasPrefix(b, segments[1].lowerBound, segments[1].upperBound, eyJ)
        case 5:
            return segments[3].count >= 10
        default:
            return false
        }
    }

    /// Long, mixed-class, random-looking tokens. Paths, URLs, dotted names, pure hex (SHAs,
    /// UUIDs) and base64 of prose are excluded.
    private static func isHighEntropy(_ b: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ t: Table) -> Bool {
        let len = e - s
        guard len >= minEntropyTokenLength, len <= maxEntropyTokenLength else { return false }
        guard b[s] != UInt8(ascii: "/") else { return false }
        var lower = false, upper = false, digit = false, allHex = true
        var transitions = 0
        var previousClass: UInt8 = 0
        var previous: UInt8 = 0
        for i in s..<e {
            let c = b[i]
            if c == UInt8(ascii: ".") { return false }                            // domains, file names
            if c == UInt8(ascii: "/") && previous == UInt8(ascii: "/") { return false }  // URLs
            let cls = t[Int(c)]
            switch cls {
            case 1: lower = true; if c > UInt8(ascii: "f") { allHex = false }
            case 2: upper = true; if c > UInt8(ascii: "F") { allHex = false }
            case 3: digit = true
            default: if c != UInt8(ascii: "-") { allHex = false }
            }
            if i > s && cls != previousClass { transitions += 1 }
            previousClass = cls
            previous = c
        }
        guard !allHex, lower, upper, digit else { return false }
        guard Double(transitions) / Double(len - 1) >= minTransitionRatio else { return false }
        guard shannonEntropy(b, s, e) >= entropyThreshold else { return false }
        guard wordCoverage(b, s, e, t) < maxWordCoverage else { return false }
        return !decodesToProse(b, s, e)
    }

    /// Above this share of word-like characters a token reads as camelCase words, not a key.
    /// Random 32-character tokens stay under 0.66 in 999 of 1,000 cases; identifiers sit
    /// above 0.8.
    static let maxWordCoverage = 0.7

    /// Bits per character over the token's bytes (all ASCII: token bytes never exceed 0x7F).
    private static func shannonEntropy(_ b: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int) -> Double {
        withUnsafeTemporaryAllocation(of: Int.self, capacity: 128) { counts in
            counts.initialize(repeating: 0)
            for i in s..<e { counts[Int(b[i] & 0x7F)] += 1 }
            var entropy = 0.0
            let total = Double(e - s)
            for count in counts where count > 0 {
                let p = Double(count) / total
                entropy -= p * log2(p)
            }
            return entropy
        }
    }

    /// Share of characters in word-like runs: an optional capital and three or more lower-case
    /// letters ("Item", "Content", "pasteboard").
    private static func wordCoverage(_ b: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ t: Table) -> Double {
        var covered = 0
        var i = s
        while i < e {
            var j = i
            if t[Int(b[j])] == 2 { j += 1 }
            var k = j
            while k < e && t[Int(b[k])] == 1 { k += 1 }
            if k - j >= 3 {
                covered += k - i
                i = k
            } else {
                i += 1
            }
        }
        return Double(covered) / Double(e - s)
    }

    /// True when the token is base64 (standard or URL alphabet) of ordinary text with spaces.
    private static func decodesToProse(_ b: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int) -> Bool {
        var chars = (s..<e).map { i -> UInt8 in
            switch b[i] {
            case UInt8(ascii: "-"): UInt8(ascii: "+")
            case UInt8(ascii: "_"): UInt8(ascii: "/")
            default: b[i]
            }
        }
        while chars.count % 4 != 0 { chars.append(UInt8(ascii: "=")) }
        guard let decoded = Data(base64Encoded: Data(chars)), !decoded.isEmpty else { return false }
        var printable = 0, spaces = 0
        for byte in decoded {
            if byte == 0x20 { spaces += 1 }
            if (0x20...0x7E).contains(byte) || byte == 0x0A || byte == 0x09 { printable += 1 }
        }
        return Double(printable) >= Double(decoded.count) * 0.95 && spaces >= max(2, decoded.count / 12)
    }
}
