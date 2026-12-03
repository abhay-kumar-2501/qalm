import Foundation
import QalmCore

/// Taint tracking for one task (10A.5 "Taint"). Once the task has read untrusted content, every
/// later destructive or outward confirmation says so, and recipients, URLs and paths that
/// appear in untrusted content but not in the user's own words are flagged with their source.
public struct TaintTracker: Sendable {
    /// What the user said or chose: the instruction, edits, typed answers, named places, contacts.
    private var trustedText: String {
        didSet { trustedEntities = Set(Self.entities(in: trustedText)) }
    }
    /// The entities (addresses, URLs, paths, phones) in `trustedText`, matched exactly (L6): a
    /// fragment of something the user typed is not the user's words.
    private var trustedEntities: Set<String> = []
    /// Entity (lowercased) to the first untrusted source it was seen in.
    private var untrustedEntities: [String: String] = [:]
    public private(set) var sources: [String] = []
    /// Typed values the quarantined reader extracted (normalised text to source), so an argument
    /// built from one keeps its label (PRD 8.5: labels propagate through the reader's output).
    private var untrustedValues: [String: String] = [:]
    /// Sources of private data the task read (mail, files, calendar ...), in order.
    public private(set) var privateSources: [String] = []
    /// Secret-looking tokens (letters and digits, 6+ characters) read in untrusted content, to the
    /// source, so a URL that smuggles one out is caught (§6.7). Capped; private sources get more room.
    private var untrustedTokens: [String: String] = [:]
    /// The same for the user's own files (`recordPrivate`): checked only against URLs, never as
    /// untrusted influence.
    private var privateTokens: [String: String] = [:]

    public init(instruction: String) {
        trustedText = instruction.lowercased()
        trustedEntities = Set(Self.entities(in: trustedText))
    }

    /// What a checkpoint keeps (PRD 4.9, 8.5): the trusted text, each untrusted entity with its
    /// source, and the sources, so a resumed task flags the same values.
    public struct Saved: Codable, Sendable, Equatable {
        public var trustedText: String
        public var untrustedEntities: [String: String]
        public var sources: [String]
        // Phase 2b; absent in older files.
        public var untrustedValues: [String: String]?
        public var privateSources: [String]?
        // S0; absent in older files.
        public var untrustedTokens: [String: String]?
        public var privateTokens: [String: String]?
    }

    public var saved: Saved {
        Saved(trustedText: trustedText, untrustedEntities: untrustedEntities, sources: sources,
              untrustedValues: untrustedValues, privateSources: privateSources,
              untrustedTokens: untrustedTokens, privateTokens: privateTokens)
    }

    public init(saved: Saved) {
        trustedText = saved.trustedText
        trustedEntities = Set(Self.entities(in: saved.trustedText))
        untrustedTokens = saved.untrustedTokens ?? [:]
        privateTokens = saved.privateTokens ?? [:]
        untrustedEntities = saved.untrustedEntities
        sources = saved.sources
        untrustedValues = saved.untrustedValues ?? [:]
        privateSources = saved.privateSources ?? saved.sources.filter(Self.isPrivateSource)
    }

    public var isTainted: Bool { !sources.isEmpty }

    /// Adds text the user typed or picked.
    public mutating func trust(_ text: String) { trustedText += "\n" + text.lowercased() }

    /// Records untrusted content read from `source`.
    public mutating func recordUntrusted(_ content: String, source: String) {
        if !sources.contains(source) { sources.append(source) }
        if Self.isPrivateSource(source), !privateSources.contains(source) { privateSources.append(source) }
        for entity in Self.entities(in: content) where untrustedEntities[entity] == nil {
            untrustedEntities[entity] = source
        }
        Self.recordTokens(content, source: source, into: &untrustedTokens, cap: Self.isPrivateSource(source) ? 3_000 : 1_000)
    }

    /// Records the user's own data (a file they named, inside the scope, not a download): it makes
    /// the task hold private data, but it is not untrusted content, so it taints nothing and labels
    /// no argument. Its tokens are still caught in a URL.
    public mutating func recordPrivate(_ content: String, source: String) {
        if !privateSources.contains(source) { privateSources.append(source) }
        Self.recordTokens(content, source: source, into: &privateTokens, cap: 2_000)
    }

    private static func recordTokens(_ content: String, source: String, into tokens: inout [String: String], cap: Int) {
        for token in content.lowercased().split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) })
        where token.count >= 6 && token.contains(where: \.isLetter) && token.contains(where: \.isNumber) {
            guard tokens.count < cap else { break }
            if tokens[String(token)] == nil { tokens[String(token)] = source }
        }
    }

    /// Records typed values extracted from untrusted content (the quarantined reader's fields).
    /// Short values (under 4 characters) carry no provenance worth tracking.
    public mutating func recordUntrustedValues(_ values: [String], source: String) {
        for value in values {
            recordUntrusted(value, source: source)
            let key = Self.normalised(value)
            guard key.count >= 4, untrustedValues[key] == nil, untrustedValues.count < 2_000 else { continue }
            untrustedValues[key] = source
        }
    }

    /// True when the task has read private data (PRD 8.5 rule of two, item b).
    public var hasReadPrivateData: Bool { !privateSources.isEmpty }

    /// Mail, files, calendar, reminders, contacts, notes, the clipboard, Finder and shortcut
    /// output are the user's private data; a web page is not (PRD 8.5 `private:<source>`).
    public static func isPrivateSource(_ source: String) -> Bool {
        let s = source.lowercased()
        return !(s.hasPrefix("safari") || s.hasPrefix("web") || s.hasPrefix("page") || s.hasPrefix("http"))
    }

    /// Values shorter than this never count as the user's words ("a", "yes", "app" appear in
    /// almost any instruction).
    public static let minimumUserTextLength = 4

    /// True when `text` is (normalised) a run of whole words of what the user typed or chose, at
    /// least `minimumUserTextLength` characters long. "amazon" in "order from amazon" counts;
    /// "zon", or "am" inside "amazon", does not.
    public func isUserText(_ text: String) -> Bool {
        let n = Self.normalised(text)
        guard n.count >= Self.minimumUserTextLength else { return false }
        return (" " + Self.normalised(trustedText) + " ").contains(" " + n + " ")
    }

    /// True when `text` is whole words of the user's text, however short ("Sam"). Only for
    /// names that a trusted store must also vouch for (pinning a recipient by name).
    public func isUserWord(_ text: String) -> Bool {
        let n = Self.normalised(text)
        guard n.count >= 2 else { return false }
        return (" " + Self.normalised(trustedText) + " ").contains(" " + n + " ")
    }

    /// True when the user's words name this file: its full or `~` path; or it sits directly in a
    /// folder they named by path; or directly in a scope root they named by a word ("Desktop"); or
    /// they typed its bare name ("notes.txt") and it sits directly in a scope root. A folder word
    /// never matches a deeper folder ("notes" is not `~/Dropbox/Shared/Notes`), and a bare name
    /// never matches a same-named file deeper in the scope. Both the file's own location and,
    /// through symlinks, its target's must pass.
    public func isUserNamedPath(_ url: URL, roots: [URL] = []) -> Bool {
        let own = url.standardizedFileURL, resolved = own.resolvingSymlinksInPath()
        // The system's own /var, /tmp → /private links do not count as a different place.
        let same = resolved.path == own.path || resolved.path == "/private" + own.path
        return namesPath(own, roots: roots) && (same || namesPath(resolved, roots: roots))
    }

    private func namesPath(_ url: URL, roots: [URL]) -> Bool {
        let tokens = trustedText.split(whereSeparator: { $0.isWhitespace || ",;!?()\"'`".contains($0) })
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".:/")) }
        func norm(_ u: URL) -> String { u.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() }
        func byPath(_ u: URL) -> Bool {
            let full = u.standardizedFileURL.path.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let tilde = (u.standardizedFileURL.path as NSString).abbreviatingWithTildeInPath.lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return !full.isEmpty && tokens.contains { $0 == full || $0 == tilde }
        }
        let parent = url.deletingLastPathComponent()
        let parentName = parent.lastPathComponent.lowercased()
        let parentIsRoot = roots.contains { norm($0) == norm(parent) }
        if byPath(url) || byPath(parent) || (parentIsRoot && !parentName.contains(".") && isUserText(parentName)) { return true }
        let name = url.lastPathComponent.lowercased()
        let typed = name.contains(".") ? tokens.contains(name) : isUserText(name)
        return typed && parentIsRoot
    }

    /// True when the user's words hold a host whose registrable domain is `domain` ("open
    /// docs.example.com/d" holds example.com). An IP address counts only when typed as such. A
    /// bare word ending like a file ("backup.zip", "notes.md", "run.sh") is a file name, not a
    /// site, unless typed as an address (a scheme, "www.", a path after it, or in an email address).
    public func isUserDomain(_ domain: String) -> Bool {
        let d = domain.lowercased()
        guard !d.isEmpty else { return false }
        return trustedText.split(whereSeparator: { $0.isWhitespace || ",;!?()<>\"'`".contains($0) }).contains { raw in
            var t = Substring(raw)
            var addressed = false
            if let r = t.range(of: "://") { t = t[r.upperBound...]; addressed = true }
            if let at = t.lastIndex(of: "@") { t = t[t.index(after: at)...]; addressed = true }
            if let slash = t.firstIndex(where: { "/?#".contains($0) }) { t = t[..<slash]; addressed = true }
            if let colon = t.firstIndex(of: ":") { t = t[..<colon] }
            let host = t.trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
            guard host.contains("."), Domains.registrable(host) == d else { return false }
            let last = host.split(separator: ".").last.map(String.init) ?? ""
            return addressed || host.hasPrefix("www.") || !Self.fileExtensions.contains(last)
        }
    }

    /// Endings that make a bare typed word a file name rather than a site.
    static let fileExtensions: Set<String> = [
        "zip", "md", "sh", "txt", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "csv", "json", "png", "jpg", "jpeg",
        "gif", "heic", "webp", "svg", "mov", "mp4", "mp3", "m4a", "wav", "app", "dmg", "pkg", "py", "js", "ts", "swift",
        "rs", "go", "rb", "html", "htm", "rtf", "pages", "numbers", "key", "log", "tar", "gz", "tgz", "ics", "vcf", "xml",
        "yaml", "yml", "toml", "plist", "epub", "psd", "ai", "sketch", "ipynb",
    ]

    /// True when the user typed this host with this port ("192.168.1.5:8080", "http://nas.local:5000/x").
    public func isUserHostPort(_ host: String, _ port: Int) -> Bool {
        let want = "\(host.lowercased()):\(port)"
        return trustedText.split(whereSeparator: { $0.isWhitespace || ",;!?()\"'".contains($0) }).contains { raw in
            let afterScheme = raw.range(of: "://").map { raw[$0.upperBound...] } ?? raw[...]
            return afterScheme.split(whereSeparator: { "/?#".contains($0) }).first.map(String.init) == want
        }
    }

    /// True when the user typed a public suffix as its own token: ".com", or "co.uk" / ".co.uk" for
    /// a suffix of more than one label (so a bare label like "amazon" can pin amazon.co.uk).
    public func isUserSuffix(_ suffix: String) -> Bool {
        let s = suffix.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !s.isEmpty else { return false }
        return trustedText.split(whereSeparator: { $0.isWhitespace || ",;:!?()\"'".contains($0) }).contains { raw in
            var t = Substring(raw)
            while t.count > 1, t.last == "." { t.removeLast() }
            return t == "." + s || (s.contains(".") && t == s)
        }
    }

    /// The source of a value this task read that `compact` (lowercased letters and digits only)
    /// carries: a whole tracked entity, token or reader value, or any 6-character run of a token
    /// or reader value that is not also in the user's words; tokens of the user's own files count
    /// too. Nil when none. `runs: false` asks only for a whole untrusted entity or token (prose a
    /// model wrote often shares runs with what it read, and a file edit repeats the file's own).
    public func untrustedValueHit(in compact: String, runs matchRuns: Bool = true) -> String? {
        func squeeze(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
        func runs(_ s: String) -> [String] {
            let c = Array(s)
            return c.count < 6 ? [] : (0...(c.count - 6)).map { String(c[$0..<($0 + 6)]) }
        }
        let haystack = Set(runs(compact))
        guard !haystack.isEmpty else { return nil }
        let typed = squeeze(trustedText)
        let trusted = Set(runs(typed))
        for (entity, source) in untrustedEntities where !trustedEntities.contains(entity) {
            // A link counts by what follows its host; the host alone is judged by the domain rule.
            var rest = entity
            if let url = URL(string: entity), let host = url.host, let r = entity.range(of: host) { rest = String(entity[r.upperBound...]) }
            let e = squeeze(rest)
            if e.count >= 6, compact.contains(e), !typed.contains(e) { return source }
        }
        let values = untrustedTokens.map { ($0.key, $0.value) }
            + (matchRuns ? untrustedValues.map { (squeeze($0.key), $0.value) } + privateTokens.map { ($0.key, $0.value) } : [])
        for (value, source) in values where value.count >= 6 && !typed.contains(value) {
            if compact.contains(value) || matchRuns && runs(value).contains(where: { haystack.contains($0) && !trusted.contains($0) }) {
                return source
            }
        }
        return nil
    }

    // MARK: Argument labels (PRD 8.5)

    /// Input keys whose values are references (ids, refs), not content: they carry no label.
    static let referenceKeys: Set<String> = ["message_id", "reply_to_message_id", "draft_id", "id", "identifier",
                                             "node", "ref", "event_id", "note_id", "list_id"]

    /// The provenance labels of every string argument of a call, by input key (PRD 8.5 "every
    /// tool-call argument carries labels"):
    /// - `user`: the value is part of the user's words (or answers);
    /// - `trusted`: every address in it is a contact (`isContact`) or listed by the caller;
    /// - `untrusted:<source>`: it holds an entity or a reader value read in untrusted content
    ///   and not in the user's words;
    /// - `untrusted:model` once the task has read untrusted content: text the model wrote after
    ///   that, whose provenance is lost inside a model turn (the v2 backstop, made explicit);
    /// - `trusted` otherwise (model text before anything untrusted was read).
    public func argumentLabels(in input: JSON, isTrusted: (String) -> Bool = { _ in false }) -> [String: Set<TaintLabel>] {
        var out: [String: Set<TaintLabel>] = [:]
        for (key, value) in input.objectValue ?? [:] where !Self.referenceKeys.contains(key) {
            var labels: Set<TaintLabel> = []
            for s in Self.strings(in: value) where !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                labels.formUnion(self.labels(of: s, isTrusted: isTrusted))
            }
            if !labels.isEmpty { out[key] = labels }
        }
        return out
    }

    func labels(of text: String, isTrusted: (String) -> Bool) -> Set<TaintLabel> {
        let entities = Self.entities(in: text)
        var flagged: Set<TaintLabel> = []
        for e in entities {
            if let source = untrustedEntities[e], !trustedEntities.contains(e), !isTrusted(e) {
                flagged.insert(TaintLabel(kind: .untrusted, source: source))
            }
        }
        if !flagged.isEmpty { return flagged }
        if isUserText(text) { return [TaintLabel(kind: .user)] }
        if !entities.isEmpty,
           entities.allSatisfy({ trustedEntities.contains($0) || isTrusted($0) }),
           Self.normalised(text) == Self.normalised(entities.joined(separator: " ")) {
            return [TaintLabel(kind: .trusted, source: "contacts")]
        }
        let n = Self.normalised(text)
        if n.count >= 8 {
            for (value, source) in untrustedValues where n.contains(value) || (value.count >= 8 && value.contains(n)) {
                return [TaintLabel(kind: .untrusted, source: source)]
            }
        }
        if isTainted { return [TaintLabel(kind: .untrusted, source: "model")] }
        return [TaintLabel(kind: .trusted, source: "model")]
    }

    /// Lowercased, letters and digits only, single spaces.
    static func normalised(_ text: String) -> String {
        let mapped = text.lowercased().map { $0.isLetter || $0.isNumber || $0 == "@" || $0 == "." ? $0 : " " }
        return String(mapped).split(separator: " ")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".@")) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Entities in a tool call's input that came from untrusted content and not from the user,
    /// as "<entity> (from <source>)".
    public func flagged(in input: JSON) -> [String] {
        var out: [String] = []
        for value in Self.strings(in: input) {
            for entity in Self.entities(in: value) {
                guard let source = untrustedEntities[entity], !trustedEntities.contains(entity) else { continue }
                let line = "\(entity) (from \(source))"
                if !out.contains(line) { out.append(line) }
            }
        }
        return out
    }

    // MARK: Extraction

    private static let emailRegex = try! NSRegularExpression(
        pattern: #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, options: [.caseInsensitive])
    private static let urlRegex = try! NSRegularExpression(
        pattern: #"\b(?:https?|ftp|file|mailto|sms|tel)://[^\s<>"')\]]+|\bwww\.[^\s<>"')\]]+"#, options: [.caseInsensitive])
    private static let pathRegex = try! NSRegularExpression(pattern: #"(?:~|/(?:Users|Volumes|private|tmp|etc|var))/[^\s"'<>]+"#)
    private static let phoneRegex = try! NSRegularExpression(pattern: #"\+?\d[\d ()-]{7,}\d"#)

    /// Email addresses, URLs, file paths and phone numbers, lowercased, trailing punctuation
    /// trimmed.
    static func entities(in text: String) -> [String] {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        var out: [String] = []
        for regex in [emailRegex, urlRegex, pathRegex, phoneRegex] {
            for m in regex.matches(in: text, range: range) {
                var e = ns.substring(with: m.range).lowercased()
                while let last = e.last, ".,;:!?".contains(last) { e.removeLast() }
                if !e.isEmpty, !out.contains(e) { out.append(e) }
            }
        }
        return out
    }

    /// Every string value in a JSON tree.
    static func strings(in json: JSON) -> [String] {
        switch json {
        case .string(let s): return [s]
        case .array(let a): return a.flatMap(strings(in:))
        case .object(let o): return o.keys.sorted().flatMap { strings(in: o[$0]!) }
        default: return []
        }
    }
}
