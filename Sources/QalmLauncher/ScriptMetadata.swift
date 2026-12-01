import CryptoKit
import Foundation

// Pure parts of script commands (v2 10.13): metadata, argument splitting, risk scan, permissions.

/// How a script's output is shown.
enum ScriptMode: String, Codable, Sendable, Equatable, CaseIterable {
    /// The HUD output panel.
    case output
    /// The first line in the command-bar row.
    case inline
    /// Only a short Island result.
    case silent
}

/// Metadata read from comment lines in the first 30 lines of a script.
struct ScriptMetadata: Equatable, Sendable {
    static let defaultTimeout: Double = 60
    static let timeoutRange: ClosedRange<Double> = 1...3600
    static let maxArguments = 3

    var title: String?
    var mode: ScriptMode = .output
    /// Placeholder names of `argument1` to `argument3`, in order.
    var arguments: [String] = []
    var needsConfirmation = false
    var timeout: Double = defaultTimeout
}

/// Reads `@qalm.*` tags and their `@raycast.*` equivalents. `@qalm.` wins where both are present.
enum ScriptMetadataParser {
    static let scanLines = 30

    static func parse(_ text: String) -> ScriptMetadata {
        var qalm: [String: String] = [:]
        var raycast: [String: String] = [:]
        var count = 0
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            count += 1
            if count > scanLines { break }
            guard let body = commentBody(String(rawLine)) else { continue }
            for (prefix, isQalm) in [("@qalm.", true), ("@raycast.", false)] where body.hasPrefix(prefix) {
                let rest = body.dropFirst(prefix.count)
                let key = rest.prefix { !$0.isWhitespace }
                let value = rest.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty else { continue }
                if isQalm {
                    if qalm[String(key)] == nil { qalm[String(key)] = value }
                } else if raycast[String(key)] == nil {
                    raycast[String(key)] = value
                }
            }
        }

        var meta = ScriptMetadata()
        if let title = (qalm["title"] ?? raycast["title"]).map(clean), !title.isEmpty { meta.title = title }
        if let mode = qalm["mode"].flatMap(qalmMode) ?? raycast["mode"].flatMap(raycastMode) { meta.mode = mode }
        for index in 1...ScriptMetadata.maxArguments {
            let key = "argument\(index)"
            guard let raw = qalm[key] ?? raycast[key] else { break }
            meta.arguments.append(placeholder(raw, index: index))
        }
        if let confirm = qalm["confirm"] ?? raycast["needsConfirmation"] {
            meta.needsConfirmation = isTrue(confirm)
        }
        if let raw = qalm["timeout"], let seconds = Double(raw.trimmingCharacters(in: .whitespaces)), seconds.isFinite {
            meta.timeout = min(max(seconds, ScriptMetadata.timeoutRange.lowerBound), ScriptMetadata.timeoutRange.upperBound)
        }
        return meta
    }

    /// The text after a comment marker (`#`, `//`, `--`, `;`), trimmed, or nil for other lines.
    static func commentBody(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for marker in ["#", "//", "--", ";"] where trimmed.hasPrefix(marker) {
            return trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    private static func clean(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespaces)
    }

    private static func qalmMode(_ value: String) -> ScriptMode? {
        ScriptMode(rawValue: value.lowercased())
    }

    /// Raycast: `fullOutput` → output, `compact` and `silent` → silent, `inline` → inline.
    private static func raycastMode(_ value: String) -> ScriptMode? {
        switch value.lowercased() {
        case "fulloutput", "output": .output
        case "compact", "silent": .silent
        case "inline": .inline
        default: nil
        }
    }

    private static func isTrue(_ value: String) -> Bool {
        ["true", "yes", "1"].contains(value.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// A bare name (`query`) or a Raycast-style object (`{ "type": "text", "placeholder": "Query" }`).
    static func placeholder(_ raw: String, index: Int) -> String {
        let fallback = "argument \(index)"
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("{") {
            guard let range = trimmed.range(of: "\"placeholder\"") else { return fallback }
            let after = trimmed[range.upperBound...].drop { $0.isWhitespace || $0 == ":" }
            guard after.first == "\"" else { return fallback }
            let value = after.dropFirst().prefix { $0 != "\"" }
            let cleaned = clean(String(value))
            return cleaned.isEmpty ? fallback : cleaned
        }
        let cleaned = clean(trimmed)
        return cleaned.isEmpty ? fallback : cleaned
    }
}

/// Shell-like splitting of the text typed after a script's title: whitespace separates,
/// `'…'` is literal, `"…"` honours `\"` and `\\`, and a backslash outside quotes escapes the next
/// character. An unclosed quote runs to the end of the text.
enum ArgumentSplitter {
    static func split(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inWord = false
        var iterator = Array(text).makeIterator()
        enum Quote { case none, single, double }
        var quote = Quote.none
        while let ch = iterator.next() {
            switch quote {
            case .single:
                if ch == "'" { quote = .none } else { current.append(ch) }
            case .double:
                if ch == "\"" {
                    quote = .none
                } else if ch == "\\" {
                    guard let next = iterator.next() else { current.append(ch); break }
                    if next == "\"" || next == "\\" || next == "$" || next == "`" {
                        current.append(next)
                    } else {
                        current.append(ch)
                        current.append(next)
                    }
                } else {
                    current.append(ch)
                }
            case .none:
                if ch.isWhitespace {
                    if inWord { result.append(current); current = ""; inWord = false }
                } else if ch == "'" {
                    quote = .single; inWord = true
                } else if ch == "\"" {
                    quote = .double; inWord = true
                } else if ch == "\\" {
                    inWord = true
                    if let next = iterator.next() { current.append(next) }
                } else {
                    current.append(ch); inWord = true
                }
            }
        }
        if inWord { result.append(current) }
        return result
    }
}

/// Patterns that make a script dangerous (10.13).
enum ScriptRiskFinding: String, Sendable, Equatable, CaseIterable {
    case sudo, recursiveRemove, dd, mkfs, diskutilErase, shutdown, pipeToShell, forkBomb

    var reason: String {
        switch self {
        case .sudo: "uses sudo"
        case .recursiveRemove: "removes files recursively (rm -r)"
        case .dd: "uses dd"
        case .mkfs: "formats a file system (mkfs)"
        case .diskutilErase: "erases a disk (diskutil erase)"
        case .shutdown: "shuts the Mac down"
        case .pipeToShell: "pipes text into a shell"
        case .forkBomb: "contains a fork bomb"
        }
    }
}

/// A conservative text scan. Comment-only lines (`#`) are skipped so metadata such as
/// `@qalm.title Shutdown helper` does not count; everything else is matched as plain text.
enum ScriptRisk {
    static func scan(_ text: String) -> [ScriptRiskFinding] {
        var found = Set<ScriptRiskFinding>()
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        let code = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        for line in code {
            if matches(line, #"(^|[^A-Za-z0-9_.-])sudo($|[^A-Za-z0-9_-])"#) { found.insert(.sudo) }
            if hasRecursiveRemove(line) { found.insert(.recursiveRemove) }
            if matches(line, #"(^|[\s;|&(`$])dd\s"#) { found.insert(.dd) }
            if matches(line, #"(^|[^A-Za-z0-9_-])mkfs([.\s]|$)"#) { found.insert(.mkfs) }
            if matches(line, #"diskutil\s+(\S*\s+)?\S*erase"#, caseInsensitive: true) { found.insert(.diskutilErase) }
            if matches(line, #"(^|[^A-Za-z0-9_-])shutdown($|[^A-Za-z0-9_-])"#) { found.insert(.shutdown) }
            if matches(line, #"\|\s*(sudo\s+)?(\S*/)?(env\s+)?(\S*/)?(sh|bash|zsh|dash|ksh|fish)($|[\s;)&|])"#) {
                found.insert(.pipeToShell)
            }
        }
        let compact = code.joined(separator: "\n").filter { !$0.isWhitespace }
        if matches(compact, #"([A-Za-z_:][A-Za-z0-9_:]*)\(\)\{\1\|\1&\};?\1"#) { found.insert(.forkBomb) }
        return ScriptRiskFinding.allCases.filter(found.contains)
    }

    /// `rm` followed by an option group with `r`/`R`, or `--recursive`, before the first operand.
    static func hasRecursiveRemove(_ line: String) -> Bool {
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ";|&()`"))
        let tokens = line.components(separatedBy: separators).filter { !$0.isEmpty }
        for (index, token) in tokens.enumerated() where token == "rm" || token.hasSuffix("/rm") {
            for option in tokens.dropFirst(index + 1) {
                guard option.hasPrefix("-"), option != "-", option != "--" else { break }
                if option == "--recursive" { return true }
                if !option.hasPrefix("--"), option.contains("r") || option.contains("R") { return true }
            }
        }
        return false
    }

    private static func matches(_ text: String, _ pattern: String, caseInsensitive: Bool = false) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else {
            return false
        }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Why a file in a script folder does not count as a script command.
enum ScriptRefusal: Equatable, Sendable {
    case notRegularFile
    case notExecutable
    case notOwnedByUser
    case writableByOthers
    case unreadable
    case tooLarge

    var reason: String {
        switch self {
        case .notRegularFile: "not a regular file"
        case .notExecutable: "not executable (chmod u+x)"
        case .notOwnedByUser: "not owned by you"
        case .writableByOthers: "writable by group or others (chmod go-w)"
        case .unreadable: "cannot be read"
        case .tooLarge: "larger than 4 MB"
        }
    }

    /// The permission rule of 10.13: an executable regular file owned by the user and not
    /// writable by group or others.
    static func check(isRegularFile: Bool, posixPermissions: Int, ownerID: UInt32, currentUserID: UInt32) -> ScriptRefusal? {
        guard isRegularFile else { return .notRegularFile }
        guard ownerID == currentUserID else { return .notOwnedByUser }
        guard posixPermissions & 0o022 == 0 else { return .writableByOthers }
        guard posixPermissions & 0o100 != 0 else { return .notExecutable }
        return nil
    }
}

/// Adds `/opt/homebrew/bin` and `/usr/local/bin` to `PATH` (when missing).
enum ScriptEnvironment {
    static let extraPaths = ["/opt/homebrew/bin", "/usr/local/bin"]

    static func make(base: [String: String]) -> [String: String] {
        var env = base
        var parts = (env["PATH"] ?? "").split(separator: ":").map(String.init).filter { !$0.isEmpty }
        if parts.isEmpty { parts = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"] }
        for path in extraPaths where !parts.contains(path) { parts.append(path) }
        env["PATH"] = parts.joined(separator: ":")
        return env
    }
}
