import Foundation
import QalmCore
import Observation

/// A saved Spotlight query (the BeOS idea): stored in `live-queries.json`.
struct LiveQuery: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var predicate: String
    var scopes: [URL]

    init(id: UUID = UUID(), name: String, predicate: String, scopes: [URL] = []) {
        self.id = id
        self.name = name
        self.predicate = predicate
        self.scopes = scopes
    }
}

/// Text that goes inside a quoted metadata-query string.
///
/// `NSPredicate(fromMetadataQueryString:)` raises an Objective-C exception on a syntax error.
/// `FileSearch` catches it (the query then finds nothing), but user text should still never be
/// able to break the string, so a typed filter always produces a working query: control
/// characters become spaces and `FileSearch.escape` handles quotes, backslashes and wildcards.
/// Note the syntax is `kMDItemDisplayName == "*text*"cd`; `LIKE[cd]` is NSPredicate syntax and
/// is a syntax error here.
enum PredicateText {
    static func escape(_ text: String) -> String {
        var cleaned = ""
        for scalar in text.unicodeScalars {
            if scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format
                || scalar.properties.generalCategory == .lineSeparator || scalar.properties.generalCategory == .paragraphSeparator {
                cleaned.unicodeScalars.append(" ")
            } else {
                cleaned.unicodeScalars.append(scalar)
            }
        }
        return FileSearch.escape(cleaned)
    }
}

enum LiveQueryError: Error, Equatable {
    case empty
    case unknownKind(String)
    case badNumber(term: String)
    case badScope(String)
    case emptyValue(key: String)

    var message: String {
        switch self {
        case .empty: return "Add a filter, for example kind:pdf modified:7d"
        case .unknownKind(let kind): return "Unknown kind \"\(kind)\". Try pdf, image, folder, text, code, audio, video, presentation, spreadsheet or archive"
        case .badNumber(let term): return "Use a whole number of days, for example \(term.split(separator: ":").first.map(String.init) ?? "modified"):7d"
        case .badScope(let path): return "\"\(path)\" is not a folder path. Use an absolute path or ~/Folder"
        case .emptyValue(let key): return "Add a value after \(key):"
        }
    }
}

/// Parsed form of what the user typed after `?`.
struct ParsedLiveQuery: Equatable {
    var predicate: String
    var scopes: [URL]
    /// The filter text, normalised, for display and as a default name.
    var summary: String
}

/// Grammar of section 5.1, terms joined with AND:
/// `kind:`, `name:`, `modified:<N>d`, `created:<N>d`, `tag:`, `in:<path>`, and bare words.
/// Values may be quoted: `name:"annual report"`.
enum LiveQueryParser {
    static let kinds: [String: String] = [
        "pdf": "com.adobe.pdf",
        "image": "public.image",
        "folder": "public.folder",
        "text": "public.text",
        "code": "public.source-code",
        "audio": "public.audio",
        "video": "public.movie",
        "presentation": "public.presentation",
        "spreadsheet": "public.spreadsheet",
        "archive": "public.archive",
    ]

    /// Strips a leading `?` and reports whether the text is a live query request.
    static func filterText(from query: String) -> String? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("?") else { return nil }
        return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    static func parse(_ filter: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Result<ParsedLiveQuery, LiveQueryError> {
        var clauses: [String] = []
        var scopes: [URL] = []
        var summary: [String] = []

        for term in tokenize(filter) {
            let (key, value) = split(term)
            switch key {
            case "kind"?:
                guard let value, !value.isEmpty else { return .failure(.emptyValue(key: "kind")) }
                guard let uti = kinds[value.lowercased()] else { return .failure(.unknownKind(value)) }
                clauses.append("kMDItemContentTypeTree == \"\(uti)\"")
                summary.append("kind:\(value.lowercased())")
            case "name"?:
                guard let value, !value.isEmpty else { return .failure(.emptyValue(key: "name")) }
                clauses.append("kMDItemDisplayName == \"*\(PredicateText.escape(value))*\"cd")
                summary.append("name:\(quoteIfNeeded(value))")
            case "modified"?, "created"?:
                guard let key, let value, !value.isEmpty else { return .failure(.emptyValue(key: key ?? "modified")) }
                guard let days = days(from: value) else { return .failure(.badNumber(term: term)) }
                let attribute = key == "modified" ? "kMDItemContentModificationDate" : "kMDItemContentCreationDate"
                clauses.append("\(attribute) >= $time.today(-\(days))")
                summary.append("\(key):\(days)d")
            case "tag"?:
                guard let value, !value.isEmpty else { return .failure(.emptyValue(key: "tag")) }
                clauses.append("kMDItemUserTags == \"\(PredicateText.escape(value))\"")
                summary.append("tag:\(quoteIfNeeded(value))")
            case "in"?:
                guard let value, !value.isEmpty else { return .failure(.emptyValue(key: "in")) }
                guard let url = scopeURL(value, home: home) else { return .failure(.badScope(value)) }
                if !scopes.contains(url) { scopes.append(url) }
                summary.append("in:\(quoteIfNeeded(value))")
            default:
                let word = term
                let escaped = PredicateText.escape(word)
                // A prefix match on the file's text: a leading wildcard there makes Spotlight scan
                // every document's content.
                clauses.append("(kMDItemTextContent == \"\(escaped)*\"cd || kMDItemDisplayName == \"*\(escaped)*\"cd)")
                summary.append(quoteIfNeeded(word))
            }
        }
        guard !clauses.isEmpty else { return .failure(.empty) }
        return .success(ParsedLiveQuery(predicate: clauses.joined(separator: " && "),
                                        scopes: scopes, summary: summary.joined(separator: " ")))
    }

    /// Splits on whitespace, keeping double-quoted runs together (quotes are dropped).
    static func tokenize(_ text: String) -> [String] {
        var terms: [String] = []
        var current = ""
        var inQuotes = false
        var hasContent = false
        for ch in text {
            if ch == "\"" {
                inQuotes.toggle()
                hasContent = true
            } else if ch.isWhitespace, !inQuotes {
                if hasContent { terms.append(current) }
                current = ""
                hasContent = false
            } else {
                current.append(ch)
                hasContent = true
            }
        }
        if hasContent { terms.append(current) }
        return terms
    }

    private static let keys: Set<String> = ["kind", "name", "modified", "created", "tag", "in"]

    private static func split(_ term: String) -> (String?, String?) {
        guard let colon = term.firstIndex(of: ":") else { return (nil, nil) }
        let key = term[..<colon].lowercased()
        guard keys.contains(key) else { return (nil, nil) }
        return (key, String(term[term.index(after: colon)...]))
    }

    private static func days(from value: String) -> Int? {
        var digits = value.lowercased()
        if digits.hasSuffix("d") { digits.removeLast() }
        guard !digits.isEmpty, digits.count <= 5, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }

    private static func scopeURL(_ value: String, home: URL) -> URL? {
        var path = value
        if path == "~" { path = home.path }
        else if path.hasPrefix("~/") { path = home.path + "/" + path.dropFirst(2) }
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    private static func quoteIfNeeded(_ value: String) -> String {
        value.contains(where: \.isWhitespace) ? "\"\(value)\"" : value
    }
}

/// `~/Library/Application Support/qalm/live-queries.json`, written atomically on every change.
@MainActor @Observable final class LiveQueryStore {
    private(set) var queries: [LiveQuery] = []
    private(set) var lastError: String?
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let log: Log
    /// Set when the unreadable file could not be copied aside: saving would destroy it, so it waits
    /// until the user acts (`discardUnreadableFile`).
    private(set) var saveBlocked = false

    init(fileURL: URL, log: Log = Log()) {
        self.fileURL = fileURL
        self.log = log
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL) else { queries = []; return }
        do {
            queries = try JSONDecoder().decode([LiveQuery].self, from: data)
        } catch {
            // The next save would replace the unreadable file with an empty list: keep a copy.
            let backup = fileURL.appendingPathExtension("bak")
            try? FileManager.default.removeItem(at: backup)
            let copied: Bool
            do { try FileManager.default.copyItem(at: fileURL, to: backup); copied = true } catch { copied = false }
            log.error("live-queries.json could not be read", category: "launcher")
            saveBlocked = !copied
            lastError = copied
                ? "Your saved searches could not be read. A copy was kept next to the file as live-queries.json.bak."
                : "Your saved searches could not be read, and a copy could not be kept. New searches are not saved until you start over."
            queries = []
        }
    }

    func query(id: UUID) -> LiveQuery? { queries.first { $0.id == id } }

    @discardableResult
    func add(name: String, predicate: String, scopes: [URL]) -> LiveQuery {
        let query = LiveQuery(name: name, predicate: predicate, scopes: scopes)
        queries.append(query)
        save()
        return query
    }

    func update(_ query: LiveQuery) {
        guard let index = queries.firstIndex(where: { $0.id == query.id }) else { return }
        queries[index] = query
        save()
    }

    func delete(id: UUID) {
        queries.removeAll { $0.id == id }
        save()
    }

    /// Lets saving replace the unreadable file (the user chose to start over).
    func discardUnreadableFile() {
        saveBlocked = false
        lastError = nil
    }

    private func save() {
        guard !saveBlocked else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(queries).write(to: fileURL, options: .atomic)
            lastError = nil
        } catch {
            log.error("live-queries.json could not be written", category: "launcher")
            lastError = "Saving failed: \(error.localizedDescription)"
        }
    }
}
