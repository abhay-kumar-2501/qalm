import Foundation
import QalmCore

// Shared plumbing for the tier 1 tools: strict-schema builders, input access, path rules,
// result encoding and date parsing. Nothing here touches the system.

/// Builders for strict JSON schemas (`additionalProperties: false`, every property required).
/// An optional argument is declared nullable: the model passes `null`.
enum Schema {
    static func string(_ description: String, nullable: Bool = false, values: [String]? = nil) -> JSON {
        var schema: [String: JSON] = ["type": nullable ? ["string", "null"] : "string", "description": .string(description)]
        if let values { schema["enum"] = .array(values.map { .string($0) } + (nullable ? [.null] : [])) }
        return .object(schema)
    }

    static func integer(_ description: String, nullable: Bool = false) -> JSON {
        ["type": nullable ? ["integer", "null"] : "integer", "description": .string(description)]
    }

    static func boolean(_ description: String, nullable: Bool = false) -> JSON {
        ["type": nullable ? ["boolean", "null"] : "boolean", "description": .string(description)]
    }

    static func array(of items: JSON, _ description: String) -> JSON {
        ["type": "array", "items": items, "description": .string(description)]
    }

    static func object(_ properties: [(String, JSON)], description: String? = nil) -> JSON {
        var schema: [String: JSON] = [
            "type": "object",
            "properties": .object(Dictionary(properties, uniquingKeysWith: { _, last in last })),
            "required": .array(properties.map { .string($0.0) }),
            "additionalProperties": false,
        ]
        if let description { schema["description"] = .string(description) }
        return .object(schema)
    }
}

/// Typed access to a tool call's input. `null`, a missing key and an empty string all read as
/// "not given" for optional text.
struct ToolArgs {
    let json: JSON
    init(_ json: JSON) { self.json = json }

    func string(_ key: String) -> String? {
        guard let value = json[key]?.stringValue else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Text that must keep its whitespace (bodies, notes).
    func rawString(_ key: String) -> String? {
        guard let value = json[key]?.stringValue, !value.isEmpty else { return nil }
        return value
    }

    func int(_ key: String) -> Int? { json[key]?.intValue }
    func bool(_ key: String) -> Bool? { json[key]?.boolValue }
    func strings(_ key: String) -> [String] { (json[key]?.arrayValue ?? []).compactMap(\.stringValue) }
    func objects(_ key: String) -> [JSON] { (json[key]?.arrayValue ?? []).filter { $0.objectValue != nil } }
    func ints(_ key: String) -> [Int] { (json[key]?.arrayValue ?? []).compactMap(\.intValue) }
}

/// Result helpers: tools return JSON text, plain failures, or untrusted content with a source.
enum ToolResult {
    static func json(_ value: JSON, links: [String] = []) -> AutopilotToolOutput {
        AutopilotToolOutput(content: value.encodedString, resultLinks: links)
    }

    /// Text read from outside (files, mail, pages): the engine wraps it as untrusted (10A.5).
    static func untrusted(_ value: JSON, source: String, links: [String] = []) -> AutopilotToolOutput {
        AutopilotToolOutput(content: value.encodedString, untrusted: true, source: source, resultLinks: links)
    }

    static func fail(_ code: String, _ message: String) -> AutopilotToolOutput {
        .error("\(code): \(message)")
    }
}

enum ToolText {
    static func plural(_ count: Int, _ one: String, _ many: String? = nil) -> String {
        "\(count) \(count == 1 ? one : (many ?? one + "s"))"
    }

    /// `/Users/me/Desktop/a` as `~/Desktop/a`.
    static func shortPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = url.path
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static func truncate(_ text: String, to limit: Int) -> (text: String, truncated: Bool) {
        guard text.count > limit else { return (text, false) }
        return (String(text.prefix(limit)), true)
    }
}

/// Path rules shared by every file-touching tool (10A.5 Files).
struct PathGuard {
    let scope: AutopilotScope

    /// An absolute path (a leading `~` is expanded) inside the allowed roots, else nil.
    func resolve(_ raw: String) -> URL? {
        let expanded = (raw as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        return scope.allows(url) ? url : nil
    }

    static let outside = "the path is outside the folders a background task may use (Settings > Background tasks > Folders), or hidden"
}

enum DateParsing {
    /// ISO 8601 with or without a zone, `yyyy-MM-dd HH:mm`, or a bare date (midnight local).
    static func parse(_ text: String, timeZone: TimeZone = .current) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        let withZone = ISO8601DateFormatter()
        withZone.formatOptions = [.withInternetDateTime]
        if let date = withZone.date(from: text) { return date }
        withZone.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withZone.date(from: text) { return date }
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    static func iso(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

/// Never overwrite: a name clash gets a numeric suffix ("a.png", "a 2.png", "a 3.png").
enum UniqueName {
    static func url(for desired: URL, fileManager: FileManager = .default) -> URL {
        guard fileManager.fileExists(atPath: desired.path) else { return desired }
        let folder = desired.deletingLastPathComponent()
        let ext = desired.pathExtension
        let base = desired.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = folder.appendingPathComponent(name)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }
}

/// Items past this many in one call ask first (10A.3: "bulk (over 50 items) asks first").
let bulkItemLimit = 50
