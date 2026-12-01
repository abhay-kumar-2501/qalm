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

    public init(instruction: String) { trustedText = instruction.lowercased() }

    /// What a checkpoint keeps (PRD 4.9, 8.5): the trusted text, each untrusted entity with its
    /// source, and the sources, so a resumed task flags the same values.
    public struct Saved: Codable, Sendable, Equatable {
        public var trustedText: String
        public var untrustedEntities: [String: String]
        public var sources: [String]
    }

    public var saved: Saved { Saved(trustedText: trustedText, untrustedEntities: untrustedEntities, sources: sources) }

    public init(saved: Saved) {
        trustedText = saved.trustedText
        untrustedEntities = saved.untrustedEntities
        sources = saved.sources
    }

    public var isTainted: Bool { !sources.isEmpty }

    /// Adds text the user typed or picked.
    public mutating func trust(_ text: String) { trustedText += "\n" + text.lowercased() }

    /// Records untrusted content read from `source`.
    public mutating func recordUntrusted(_ content: String, source: String) {
        if !sources.contains(source) { sources.append(source) }
        for entity in Self.entities(in: content) where untrustedEntities[entity] == nil {
            untrustedEntities[entity] = source
        }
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
