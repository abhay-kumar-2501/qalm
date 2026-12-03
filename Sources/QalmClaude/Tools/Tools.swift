import AppKit
import Foundation
import QalmCore
import Synchronization
import UniformTypeIdentifiers

// MARK: open_app

struct OpenAppTool: ClaudeTool {
    static let name = "open_app"
    static let description = "Open (launch or bring forward) an application installed on this Mac, by name."
    static let parameters = [ToolParameter(name: "name", kind: .string, description: "Application name, e.g. \"Safari\".", required: true)]

    func policy(for input: [String: JSON]) -> ToolPolicy { .auto }

    @MainActor func run(input: [String: JSON], context: AppContext) async -> ToolOutput {
        let name = input["name"]?.stringValue ?? ""
        guard let url = Self.resolve(name) else { return .error("No installed application matches \"\(name)\".") }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            return .ok("Opened \(url.deletingPathExtension().lastPathComponent).")
        } catch {
            return .error("Could not open \(url.deletingPathExtension().lastPathComponent).")
        }
    }

    static let searchDirectories: [URL] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                "/System/Library/CoreServices/Applications"].map { URL(fileURLWithPath: $0) }
            + [home.appendingPathComponent("Applications")]
    }()

    static func installedApps(in directories: [URL] = searchDirectories) -> [URL] {
        let fm = FileManager.default
        return directories.flatMap { dir in
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
                .filter { $0.pathExtension == "app" }
        }
    }

    /// Exact name (case-insensitive) first, then the best fuzzy match.
    static func resolve(_ name: String, among apps: [URL] = installedApps()) -> URL? {
        let query = name.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return nil }
        let bare = query.lowercased().hasSuffix(".app") ? String(query.dropLast(4)) : query
        if let exact = apps.first(where: { $0.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(bare) == .orderedSame }) {
            return exact
        }
        var best: (url: URL, score: Double)?
        for app in apps {
            guard let match = FuzzyMatcher.score(query: bare, candidate: app.deletingPathExtension().lastPathComponent) else { continue }
            if match.score > (best?.score ?? 0.3) { best = (app, match.score) }
        }
        return best?.url
    }
}

// MARK: open_file

/// Decides whether opening a path can run code (confirm) or just shows a document.
enum OpenFileClassifier {
    enum Target: Equatable {
        case document(URL)
        case risky(URL, reason: String)
        case missing(String)
    }

    static let installerExtensions: Set<String> = ["pkg", "mpkg", "dmg", "mobileconfig", "prefpane", "saver",
                                                    "kext", "qlgenerator", "mdimporter", "appex", "xpc", "plugin"]
    static let scriptExtensions: Set<String> = ["sh", "bash", "zsh", "csh", "ksh", "fish", "command", "tool", "terminal",
                                                 "py", "rb", "pl", "php", "js", "jxa", "lua", "tcl", "swift",
                                                 "scpt", "scptd", "applescript", "workflow", "action", "shortcut",
                                                 "jar", "exe", "bat", "app", "webloc", "inetloc", "fileloc"]

    static func classify(_ path: String) -> Target {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           !trimmed.hasPrefix("/"), !trimmed.hasPrefix("~") {
            if scheme != "file" { return .risky(url, reason: "This is a \(scheme): link, not a file.") }
            return classify(fileURL: url)
        }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return classify(fileURL: URL(fileURLWithPath: expanded).standardizedFileURL)
    }

    static func classify(fileURL url: URL) -> Target {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return .missing(url.path) }
        let ext = url.pathExtension.lowercased()
        if ext == "app" { return .risky(url, reason: "This is an application.") }
        if installerExtensions.contains(ext) { return .risky(url, reason: "This is an installer or system extension.") }
        if scriptExtensions.contains(ext) { return .risky(url, reason: "This file can run code.") }
        if let type = UTType(filenameExtension: ext) {
            if type.conforms(to: .application) || type.conforms(to: .applicationBundle) || type.conforms(to: .applicationExtension) {
                return .risky(url, reason: "This is an application.")
            }
            if type.conforms(to: .script) || type.conforms(to: .shellScript) || type.conforms(to: .executable) {
                return .risky(url, reason: "This file can run code.")
            }
        }
        if let values = try? url.resourceValues(forKeys: [.isApplicationKey, .isPackageKey]), values.isApplication == true {
            return .risky(url, reason: "This is an application.")
        }
        if !isDir.boolValue, fm.isExecutableFile(atPath: url.path) {
            return .risky(url, reason: "This file is executable.")
        }
        return .document(url)
    }
}

struct OpenFileTool: ClaudeTool {
    static let name = "open_file"
    static let description = "Open a file or folder with its default application. Takes an absolute path (\"~\" allowed)."
    static let parameters = [ToolParameter(name: "path", kind: .string, description: "Absolute path of the file or folder.", required: true)]

    func policy(for input: [String: JSON]) -> ToolPolicy {
        switch OpenFileClassifier.classify(input["path"]?.stringValue ?? "") {
        case .document, .missing: return .auto
        case .risky: return .confirmEveryTime(.outward)
        }
    }

    func confirmation(for input: [String: JSON]) -> ConfirmationRequest {
        let path = input["path"]?.stringValue ?? ""
        var reason = ""
        if case .risky(_, let r) = OpenFileClassifier.classify(path) { reason = r }
        return ConfirmationRequest(title: "Let Claude open this item?", message: "\(reason) Opening it may run code.",
                                   detail: path, confirmTitle: "Open", style: .outward)
    }

    @MainActor func run(input: [String: JSON], context: AppContext) async -> ToolOutput {
        switch OpenFileClassifier.classify(input["path"]?.stringValue ?? "") {
        case .missing(let path):
            return .error("No file exists at \(path).")
        case .document(let url), .risky(let url, _):
            return NSWorkspace.shared.open(url) ? .ok("Opened \(url.isFileURL ? url.path : url.absoluteString).")
                                                : .error("Could not open the item.")
        }
    }
}

// MARK: search_files

struct SearchFilesTool: ClaudeTool {
    static let name = "search_files"
    static let description = "Search files in the user's home folder by name with Spotlight. Returns names, paths and modification dates only, newest first."
    static let parameters = [
        ToolParameter(name: "query", kind: .string, description: "Text contained in the file name.", required: true),
        ToolParameter(name: "limit", kind: .integer, description: "Maximum results, 1 to 50 (default 20).", required: false),
    ]
    static let maxLimit = 50

    func policy(for input: [String: JSON]) -> ToolPolicy { .auto }

    static let maxQueryLength = 200

    /// Model text with control characters (including newlines) removed, trimmed, length-capped.
    static func sanitize(_ query: String) -> String {
        let scalars = query.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.illegalCharacters.contains($0) }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(maxQueryLength))
    }

    /// Builds the metadata query from structured input only; the model never supplies predicate
    /// syntax. Uses the `== "*text*"cd` form (`LIKE[cd]` is not valid metadata-query syntax and
    /// makes `NSPredicate(fromMetadataQueryString:)` raise). Nil when nothing searchable is left.
    static func predicate(for query: String) -> String? {
        let cleaned = sanitize(query)
        guard !cleaned.isEmpty else { return nil }
        return "kMDItemDisplayName == \"*\(FileSearch.escape(cleaned))*\"cd"
    }

    static func clampedLimit(_ value: Int?) -> Int { min(max(value ?? 20, 1), maxLimit) }

    @MainActor func run(input: [String: JSON], context: AppContext) async -> ToolOutput {
        guard let predicate = Self.predicate(for: input["query"]?.stringValue ?? "") else {
            return .error("The query is empty.")
        }
        let limit = Self.clampedLimit(input["limit"]?.intValue)
        let hits = await context.fileSearch.search(predicate: predicate,
                                                   scopes: [FileManager.default.homeDirectoryForCurrentUser],
                                                   limit: limit)
        return .ok(Self.format(hits))
    }

    static func format(_ hits: [FileHit]) -> String {
        let sorted = hits.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
        let formatter = ISO8601DateFormatter()
        let items: [JSON] = sorted.map { hit in
            var o: [String: JSON] = ["name": .string(hit.displayName), "path": .string(hit.url.path)]
            if let modified = hit.modified { o["modified"] = .string(formatter.string(from: modified)) }
            return .object(o)
        }
        return items.isEmpty ? "No files found." : JSON.array(items).encodedString
    }
}

// MARK: read_clipboard

/// What `read_clipboard` sees on the pasteboard: the declared types and the plain string.
struct ClipboardSnapshot: Sendable, Equatable {
    var types: [String]
    var text: String?
}

struct ReadClipboardTool: ClaudeTool {
    static let name = "read_clipboard"
    static let description = "Read the text currently on the clipboard (at most 20,000 characters). The user confirms each time; API keys, tokens and private keys are redacted."
    static let parameters: [ToolParameter] = []
    static let maxCharacters = 20_000

    /// Reads the pasteboard (read-only; the change count does not move). Tests pass a fake.
    let snapshot: @MainActor @Sendable () -> ClipboardSnapshot

    init(snapshot: @escaping @MainActor @Sendable () -> ClipboardSnapshot = ReadClipboardTool.systemSnapshot) {
        self.snapshot = snapshot
    }

    @MainActor static func systemSnapshot() -> ClipboardSnapshot {
        let pasteboard = NSPasteboard.general
        let types = (pasteboard.types ?? []).map(\.rawValue)
        // A concealed item's string is never even read.
        guard !PasteboardPrivacy.declaresBlockedType(types) else { return ClipboardSnapshot(types: types, text: nil) }
        return ClipboardSnapshot(types: types, text: pasteboard.string(forType: .string))
    }

    /// Every call asks: the clipboard changes between calls, so one approval must not cover the
    /// next read. `ToolBox` keeps no consent for `.confirmEveryTime`.
    func policy(for input: [String: JSON]) -> ToolPolicy { .confirmEveryTime(.outward) }

    func confirmation(for input: [String: JSON]) -> ConfirmationRequest {
        ConfirmationRequest(title: "Send clipboard text to Claude?",
                            message: "Claude asked to read your clipboard. Its text will be sent to Anthropic. Anything that looks like an API key, token or private key is replaced with a placeholder first.",
                            confirmTitle: "Send", style: .outward)
    }

    @MainActor func run(input: [String: JSON], context: AppContext) async -> ToolOutput {
        Self.output(for: snapshot())
    }

    /// Refuses blocked types (the shared `PasteboardPrivacy` set) and redacts secrets with
    /// `SecretDetector` before the text can reach the model, saying so in the result.
    static func output(for snapshot: ClipboardSnapshot) -> ToolOutput {
        if PasteboardPrivacy.declaresBlockedType(snapshot.types) {
            return .error("The clipboard holds concealed content (such as a password); it was not read.")
        }
        guard let text = snapshot.text, !text.isEmpty else {
            return .ok("The clipboard has no text.")
        }
        // Redact before clipping, over a window a little past the cap, so a token cut by the
        // cap is still recognised whole and no fragment of it is sent.
        let window = String(text.prefix(maxCharacters + 8_192))
        guard SecretDetector.looksSecret(window) else { return .ok(String(text.prefix(maxCharacters))) }
        let redacted = String(SecretDetector.redact(window).prefix(maxCharacters))
        return .ok(redacted + "\n\n[Note: qalm replaced text that looks like secrets (API keys, tokens or private keys) with [redacted ...] markers. The originals were not sent.]")
    }
}

// MARK: write_clipboard

struct WriteClipboardTool: ClaudeTool {
    static let name = "write_clipboard"
    static let description = "Put text on the clipboard. The user confirms each time."
    static let parameters = [ToolParameter(name: "text", kind: .string, description: "The text to copy.", required: true)]

    func policy(for input: [String: JSON]) -> ToolPolicy { .confirmEveryTime(.normal) }

    func confirmation(for input: [String: JSON]) -> ConfirmationRequest {
        ConfirmationRequest(title: "Copy this text to the clipboard?", message: "Claude wants to replace your clipboard with:",
                            detail: input["text"]?.stringValue ?? "", confirmTitle: "Copy", style: .normal)
    }

    @MainActor func run(input: [String: JSON], context: AppContext) async -> ToolOutput {
        PasteboardWriter.write(input["text"]?.stringValue ?? "", guard: context.pasteboardGuard)
        return .ok("The text is on the clipboard.")
    }
}

@MainActor enum PasteboardWriter {
    /// Writes plain text and marks the resulting change count as qalm' own write.
    static func write(_ text: String, guard pasteboardGuard: PasteboardGuard, pasteboard: NSPasteboard = .general) {
        // Local to this Mac (no Universal Clipboard); managers may record it, the user asked for it.
        pasteboardGuard.markOwnWrite(changeCount: LocalPasteboard.write(string: text, to: pasteboard, options: .userCopy))
    }
}

// MARK: run_shortcut

struct RunShortcutTool: ClaudeTool {
    static let name = "run_shortcut"
    static let description = "Run one of the user's Shortcuts by name, optionally with text input. Returns its text output. The user confirms each time."
    static let parameters = [
        ToolParameter(name: "name", kind: .string, description: "Exact shortcut name.", required: true),
        ToolParameter(name: "input", kind: .string, description: "Optional text input for the shortcut.", required: false),
    ]
    static let timeout: Double = 60

    func policy(for input: [String: JSON]) -> ToolPolicy { .confirmEveryTime(.outward) }

    func confirmation(for input: [String: JSON]) -> ConfirmationRequest {
        let name = input["name"]?.stringValue ?? ""
        var detail = "Shortcut: \(name)"
        if let text = input["input"]?.stringValue { detail += "\nInput:\n\(text)" }
        return ConfirmationRequest(title: "Run the shortcut \u{201C}\(name)\u{201D}?",
                                   message: "Shortcuts can change files, send messages or contact web services.",
                                   detail: detail, confirmTitle: "Run", style: .outward)
    }

    @MainActor func run(input: [String: JSON], context: AppContext) async -> ToolOutput {
        let name = input["name"]?.stringValue ?? ""
        let text = input["input"]?.stringValue
        return await Task.detached { Self.runShortcut(name: name, input: text) }.value
    }

    nonisolated static func runShortcut(name: String, input: String?) -> ToolOutput {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        let outURL = tmp.appendingPathComponent("qalm-shortcut-out-\(UUID().uuidString).txt")
        var args = ["run", name, "--output-path", outURL.path, "--output-type", "public.plain-text"]
        var inURL: URL?
        if let input {
            let url = tmp.appendingPathComponent("qalm-shortcut-in-\(UUID().uuidString).txt")
            do { try Data(input.utf8).write(to: url, options: .atomic) } catch { return .error("Could not prepare the input.") }
            inURL = url
            args += ["--input-path", url.path]
        }
        defer {
            try? fm.removeItem(at: outURL)
            if let inURL { try? fm.removeItem(at: inURL) }
        }
        let result = ProcessRunner.run(executable: "/usr/bin/shortcuts", arguments: args, timeout: timeout)
        if result.timedOut { return .error("The shortcut did not finish within 60 seconds and was stopped.") }
        let fileOutput = (try? String(contentsOf: outURL, encoding: .utf8)) ?? ""
        let output = fileOutput.isEmpty ? result.stdout : fileOutput
        if result.status != 0 {
            let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .error(message.isEmpty ? "The shortcut failed (exit \(result.status))." : String(message.prefix(2000)))
        }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .ok(trimmed.isEmpty ? "The shortcut ran and returned no text." : String(trimmed.prefix(20_000)))
    }
}

/// Runs a process synchronously with a timeout. Call off the main thread.
enum ProcessRunner {
    struct Result: Sendable { var status: Int32; var stdout: String; var stderr: String; var timedOut: Bool }

    private final class Box: @unchecked Sendable {
        let process = Process()
    }

    static func run(executable: String, arguments: [String], timeout: Double) -> Result {
        let box = Box()
        let out = Pipe(), err = Pipe()
        box.process.executableURL = URL(fileURLWithPath: executable)
        box.process.arguments = arguments
        box.process.standardOutput = out
        box.process.standardError = err
        box.process.standardInput = FileHandle.nullDevice
        do { try box.process.run() } catch {
            return Result(status: -1, stdout: "", stderr: "Could not start \(executable).", timedOut: false)
        }
        let timedOut = Mutex(false)
        let timer = DispatchWorkItem {
            if box.process.isRunning {
                timedOut.withLock { $0 = true }
                box.process.terminate()
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        let errData = Mutex(Data())
        let errReader = DispatchWorkItem { errData.withLock { $0 = err.fileHandleForReading.readDataToEndOfFile() } }
        DispatchQueue.global().async(execute: errReader)
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        box.process.waitUntilExit()
        errReader.wait()
        timer.cancel()
        return Result(status: box.process.terminationStatus,
                      stdout: String(decoding: outData, as: UTF8.self),
                      stderr: String(decoding: errData.withLock { $0 }, as: UTF8.self),
                      timedOut: timedOut.withLock { $0 })
    }
}

// MARK: AppleScript off the main thread

/// Runs AppleScript on one serial background queue (`NSAppleScript` is not thread safe). An
/// Apple Event to Notes can block for seconds (launching it, or the Automation prompt), which
/// on the main thread froze the chat panel and every other qalm window.
enum AppleScriptLane {
    enum Outcome: Equatable, Sendable { case succeeded, couldNotCompile, failed(Int) }

    private static let queue = DispatchQueue(label: "dev.qalm.claude.applescript", qos: .userInitiated)

    static func run(_ source: String) async -> Outcome {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let script = NSAppleScript(source: source) else {
                    continuation.resume(returning: .couldNotCompile)
                    return
                }
                var errorInfo: NSDictionary?
                script.executeAndReturnError(&errorInfo)
                if let errorInfo {
                    continuation.resume(returning: .failed(errorInfo[NSAppleScript.errorNumber] as? Int ?? 0))
                } else {
                    continuation.resume(returning: .succeeded)
                }
            }
        }
    }

    /// Whether the current code runs on the main thread (tests check the lane is not it).
    static func runsOnMainThread() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: Thread.isMainThread) }
        }
    }
}

// MARK: create_note

struct CreateNoteTool: ClaudeTool {
    static let name = "create_note"
    static let description = "Create a new note in Apple Notes with a title and plain-text body. The user confirms each time."
    static let parameters = [
        ToolParameter(name: "title", kind: .string, description: "Note title.", required: true),
        ToolParameter(name: "body", kind: .string, description: "Note body, plain text.", required: true),
    ]

    func policy(for input: [String: JSON]) -> ToolPolicy { .confirmEveryTime(.normal) }

    func confirmation(for input: [String: JSON]) -> ConfirmationRequest {
        let title = input["title"]?.stringValue ?? ""
        let body = input["body"]?.stringValue ?? ""
        return ConfirmationRequest(title: "Create this note in Notes?", message: "Claude wants to add a note:",
                                   detail: "\(title)\n\n\(body)", confirmTitle: "Create Note", style: .normal)
    }

    @MainActor func run(input: [String: JSON], context: AppContext) async -> ToolOutput {
        let source = Self.script(title: input["title"]?.stringValue ?? "", body: input["body"]?.stringValue ?? "")
        switch await AppleScriptLane.run(source) {
        case .couldNotCompile:
            return .error("Could not prepare the Notes command.")
        case .failed(let number):
            if number == -1743 {
                return .error("qalm is not allowed to control Notes. The user can allow it in System Settings > Privacy & Security > Automation.")
            }
            return .error("Notes reported an error (\(number)).")
        case .succeeded:
            break
        }
        return .ok("Created the note \u{201C}\(input["title"]?.stringValue ?? "")\u{201D}.")
    }

    static func appleScriptString(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func html(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func script(title: String, body: String) -> String {
        let lines = body.components(separatedBy: .newlines).map { "<div>\($0.isEmpty ? "<br>" : html($0))</div>" }
        let htmlBody = "<div><h1>\(html(title))</h1></div>" + lines.joined()
        return "tell application \"Notes\" to make new note with properties {body:\(appleScriptString(htmlBody))}"
    }
}
