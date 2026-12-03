import Foundation
import QalmCore

/// Taint tracking for one task (10A.5 "Taint"). Once the task has read untrusted content, every
/// later destructive or outward confirmation says so, and recipients, URLs and paths that
/// appear in untrusted content but not in the user's own words are flagged with their source.
public struct TaintTracker: Sendable {
    /// What the user said or chose: the instruction, edits, typed answers, named places, contacts.
    private var trustedText: String
    /// Entity (lowercased) to the first untrusted source it was seen in.
    private var untrustedEntities: [String: String] = [:]
    public private(set) var sources: [String] = []
    /// Typed values the quarantined reader extracted (normalised text to source), so an argument
    /// built from one keeps its label (PRD 8.5: labels propagate through the reader's output).
    private var untrustedValues: [String: String] = [:]
    /// Sources of private data the task read (mail, files, calendar ...), in order.
    public private(set) var privateSources: [String] = []

    public init(instruction: String) { trustedText = instruction.lowercased() }

    /// What a checkpoint keeps (PRD 4.9, 8.5): the trusted text, each untrusted entity with its
    /// source, and the sources, so a resumed task flags the same values.
    public struct Saved: Codable, Sendable, Equatable {
        public var trustedText: String
        public var untrustedEntities: [String: String]
        public var sources: [String]
        // Phase 2b; absent in older files.
        public var untrustedValues: [String: String]?
        public var privateSources: [String]?
    }

    public var saved: Saved {
        Saved(trustedText: trustedText, untrustedEntities: untrustedEntities, sources: sources,
              untrustedValues: untrustedValues, privateSources: privateSources)
    }

    public init(saved: Saved) {
        trustedText = saved.trustedText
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
            if let source = untrustedEntities[e], !trustedText.contains(e), !isTrusted(e) {
                flagged.insert(TaintLabel(kind: .untrusted, source: source))
            }
        }
        if !flagged.isEmpty { return flagged }
        if isUserText(text) { return [TaintLabel(kind: .user)] }
        if !entities.isEmpty,
           entities.allSatisfy({ trustedText.contains($0) || isTrusted($0) }),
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
                guard let source = untrustedEntities[entity], !trustedText.contains(entity) else { continue }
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

    private static let fileExtensions: Set<String> = ["txt", "pdf", "doc", "docx", "xls", "xlsx", "csv", "rtf", "pages", "numbers",
                                                      "key", "zip", "png", "jpg", "jpeg", "html", "md", "json", "command", "app"]

    /// Email addresses (also without a file extension stuck to them), URLs, file paths and phone
    /// numbers, lowercased, trailing punctuation trimmed.
    static func entities(in text: String) -> [String] {
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        var out: [String] = []
        for regex in [emailRegex, urlRegex, pathRegex, phoneRegex] {
            for m in regex.matches(in: text, range: range) {
                var e = ns.substring(with: m.range).lowercased()
                while let last = e.last, ".,;:!?".contains(last) { e.removeLast() }
                if !e.isEmpty, !out.contains(e) { out.append(e) }
                // An address inside a file name ("collector@evil.example.txt") is the address too.
                if regex === emailRegex, let dot = e.lastIndex(of: "."), fileExtensions.contains(String(e[e.index(after: dot)...])),
                   e[..<dot].split(separator: "@").last?.contains(".") == true, !out.contains(String(e[..<dot])) {
                    out.append(String(e[..<dot]))
                }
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
