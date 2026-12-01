import Foundation
import Observation
import QalmCore

// The snippets library (spec 10.15). Inserted only from the command bar: there is deliberately
// no keystroke-triggered expansion, which would need a global keyboard monitor (rule C5).

public struct Snippet: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    /// What follows `;` in the command bar. No spaces, no leading `;`.
    public var keyword: String
    public var text: String

    public init(id: UUID = UUID(), name: String, keyword: String, text: String) {
        self.id = id
        self.name = name
        self.keyword = keyword
        self.text = text
    }
}

public enum SnippetLimits {
    public static let maxCount = 500
    public static let maxTextLength = 20_000
    public static let maxNameLength = 80
    public static let maxKeywordLength = 32
}

public enum SnippetValidationError: Error, Equatable, Sendable {
    case emptyName, nameTooLong
    case invalidKeyword(String)
    case duplicateKeyword(String)
    case emptyText, textTooLong
    case tooMany

    public var message: String {
        switch self {
        case .emptyName: return "Give the snippet a name."
        case .nameTooLong: return "The name is longer than \(SnippetLimits.maxNameLength) characters."
        case .invalidKeyword(let reason): return reason
        case .duplicateKeyword(let keyword): return "Another snippet already uses the keyword \"\(keyword)\"."
        case .emptyText: return "The snippet has no text."
        case .textTooLong: return "The text is longer than \(SnippetLimits.maxTextLength) characters."
        case .tooMany: return "The library holds at most \(SnippetLimits.maxCount) snippets."
        }
    }
}

/// Fills `{date}`, `{time}`, `{clipboard}` and `{uuid}`. Pure: the clock, the clipboard and the
/// UUID source are injected, so tests need no real pasteboard. Unknown placeholders stay as typed.
public struct SnippetExpander: Sendable {
    public struct Sources: Sendable {
        public var now: @Sendable () -> Date
        public var calendar: Calendar
        /// Read only when the text contains `{clipboard}`; nil expands to an empty string.
        public var clipboard: @MainActor @Sendable () -> String?
        public var uuid: @Sendable () -> UUID

        public init(now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .current,
                    clipboard: @escaping @MainActor @Sendable () -> String?,
                    uuid: @escaping @Sendable () -> UUID = { UUID() }) {
            self.now = now
            self.calendar = calendar
            self.clipboard = clipboard
            self.uuid = uuid
        }
    }

    public static let placeholders = ["{date}", "{time}", "{clipboard}", "{uuid}"]

    /// The command bar preview: `{date}` and `{time}` filled from `now`; `{clipboard}` and `{uuid}`
    /// stay as typed (the pasteboard is never read for a preview, and a UUID would change on
    /// every keystroke).
    public static func previewText(_ text: String, now: Date, calendar: Calendar = .current) -> String {
        guard text.contains("{") else { return text }
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        return text
            .replacingOccurrences(of: "{date}", with: String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
            .replacingOccurrences(of: "{time}", with: String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0))
    }

    /// `date` is `yyyy-MM-dd` and `time` is `HH:mm` (24 hours), whatever the locale, so a snippet
    /// pastes the same text everywhere.
    @MainActor public static func expand(_ text: String, sources: Sources) -> String {
        guard text.contains("{") else { return text }
        var out = text
        let parts = sources.calendar.dateComponents([.year, .month, .day, .hour, .minute], from: sources.now())
        if out.contains("{date}") {
            out = out.replacingOccurrences(of: "{date}", with: String(
                format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
        }
        if out.contains("{time}") {
            out = out.replacingOccurrences(of: "{time}", with: String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0))
        }
        if out.contains("{uuid}") {
            // One fresh UUID per occurrence.
            while let range = out.range(of: "{uuid}") {
                out.replaceSubrange(range, with: sources.uuid().uuidString)
            }
        }
        if out.contains("{clipboard}") {
            out = out.replacingOccurrences(of: "{clipboard}", with: sources.clipboard() ?? "")
        }
        return out
    }
}

/// `snippets.json`, next to `settings.json`. Atomic writes; a file that cannot be read is moved
/// aside (`snippets.json.unreadable`) rather than overwritten.
@MainActor @Observable public final class SnippetStore {
    public private(set) var snippets: [Snippet] = []
    public private(set) var loadError: String?

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let log: Log

    public init(fileURL: URL, log: Log = Log()) {
        self.fileURL = fileURL
        self.log = log
    }

    private struct File: Codable {
        var version = 1
        var snippets: [Snippet]
    }

    public func load() {
        loadError = nil
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            snippets = []
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            snippets = try JSONDecoder().decode(File.self, from: data).snippets
        } catch {
            snippets = []
            let aside = fileURL.appendingPathExtension("unreadable")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            loadError = "snippets.json could not be read and was set aside as snippets.json.unreadable."
            log.error("snippets.json unreadable: \(error.localizedDescription)", category: "capture")
        }
    }

    /// Validates, then adds or replaces (matching `id`). Throws a `SnippetValidationError`.
    public func save(_ snippet: Snippet) throws {
        var candidate = snippet
        candidate.name = candidate.name.trimmingCharacters(in: .whitespacesAndNewlines)
        candidate.keyword = Self.normalizedKeyword(candidate.keyword)
        let isNew = !snippets.contains { $0.id == candidate.id }
        if let problem = Self.validate(candidate, among: snippets, adding: isNew) { throw problem }
        if let index = snippets.firstIndex(where: { $0.id == candidate.id }) {
            snippets[index] = candidate
        } else {
            snippets.append(candidate)
        }
        try write()
    }

    public func delete(_ id: UUID) {
        snippets.removeAll { $0.id == id }
        try? write()
    }

    public func snippet(keyword: String) -> Snippet? {
        let key = Self.normalizedKeyword(keyword)
        return snippets.first { $0.keyword == key }
    }

    public func snippet(named name: String) -> Snippet? {
        let lowered = name.lowercased()
        return snippets.first { $0.name.lowercased() == lowered || $0.keyword == lowered }
    }

    /// Keywords are lowercase, with any leading `;` removed.
    public nonisolated static func normalizedKeyword(_ raw: String) -> String {
        var key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while key.hasPrefix(";") { key.removeFirst() }
        return key
    }

    public nonisolated static func validate(_ snippet: Snippet, among existing: [Snippet], adding: Bool) -> SnippetValidationError? {
        if snippet.name.isEmpty { return .emptyName }
        if snippet.name.count > SnippetLimits.maxNameLength { return .nameTooLong }
        let keyword = snippet.keyword
        if keyword.isEmpty { return .invalidKeyword("Give the snippet a keyword to type after the semicolon.") }
        if keyword.count > SnippetLimits.maxKeywordLength { return .invalidKeyword("The keyword is longer than \(SnippetLimits.maxKeywordLength) characters.") }
        if keyword.contains(where: { $0.isWhitespace }) { return .invalidKeyword("The keyword cannot contain spaces.") }
        if existing.contains(where: { $0.keyword == keyword && $0.id != snippet.id }) { return .duplicateKeyword(keyword) }
        if snippet.text.isEmpty { return .emptyText }
        if snippet.text.count > SnippetLimits.maxTextLength { return .textTooLong }
        if adding && existing.count >= SnippetLimits.maxCount { return .tooMany }
        return nil
    }

    private func write() throws {
        try FileManager.default.ensureDirectory(at: fileURL.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(File(snippets: snippets)).write(to: fileURL, options: .atomic)
    }
}

/// Which snippets a `;` query lists, best first (exact keyword, keyword prefix, then name).
public enum SnippetSearch {
    public struct Match: Sendable, Equatable {
        public var snippet: Snippet
        public var score: Double
    }

    /// `query` is what follows the `;` (may be empty: everything, alphabetical).
    public static func matches(_ snippets: [Snippet], query: String) -> [Match] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty {
            return snippets.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                .enumerated().map { Match(snippet: $1, score: max(0.5, 0.8 - Double($0) * 0.001)) }
        }
        var out: [Match] = []
        for snippet in snippets {
            if snippet.keyword == q {
                out.append(Match(snippet: snippet, score: 1.0))
            } else if snippet.keyword.hasPrefix(q) {
                out.append(Match(snippet: snippet, score: 0.9))
            } else if let m = FuzzyMatcher.score(query: q, candidate: snippet.name) {
                out.append(Match(snippet: snippet, score: min(0.8, m.score * 0.8)))
            } else if let m = FuzzyMatcher.score(query: q, candidate: snippet.keyword) {
                out.append(Match(snippet: snippet, score: min(0.7, m.score * 0.7)))
            }
        }
        return out.sorted { $0.score != $1.score ? $0.score > $1.score : $0.snippet.name < $1.snippet.name }
    }

    /// The text after a leading `;`, or nil when the query is not a snippet query.
    public static func filter(from queryText: String) -> String? {
        guard queryText.hasPrefix(";") else { return nil }
        return String(queryText.dropFirst())
    }
}
