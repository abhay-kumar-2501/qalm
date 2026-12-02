import Foundation
import QalmCore

// Opening apps, documents and URLs (NSWorkspace, never activating), and Shortcuts.

/// Apps the tools refuse to open whatever the settings say (10A.5 App access: `deny`).
enum DeniedApps {
    /// The default-deny bundle IDs of 10A.5 (Core). The engine also enforces them; this only
    /// lets the tools refuse early with a plain reason.
    static var bundleIDs: Set<String> { Set(AutopilotAppAccessDefaults.deny.keys) }
    static let names: Set<String> = [
        "system settings", "system preferences", "passwords", "keychain access", "1password", "bitwarden",
        "keepassxc", "lastpass", "dashlane",
    ]

    static func isDenied(_ nameOrBundleID: String) -> Bool {
        bundleIDs.contains(nameOrBundleID) || names.contains(nameOrBundleID.lowercased().replacingOccurrences(of: ".app", with: ""))
    }
}

struct AppsOpenTool: AutopilotTool {
    let name = "apps_open"
    let description = "Open an app in the background by name or bundle identifier (for example Terminal or com.apple.Terminal). The app does not come to the front. Password managers and System Settings are refused."
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.localReversible
    /// The action class (PRD 8.2); fixed in code.
    func actionClass(for input: JSON) -> ActionClass? { .writeLocal }
    let workspace: any WorkspaceOpening
    var inputSchema: JSON { Schema.object([("app", Schema.string("App name or bundle identifier."))]) }

    func describe(input: JSON) -> String { "Open \(ToolArgs(input).string("app") ?? "an app") in the background" }

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        guard let app = ToolArgs(input).string("app") else { return ToolResult.fail("INVALID_INPUT", "app is required") }
        guard !DeniedApps.isDenied(app) else {
            return ToolResult.fail("DENIED", "\(app) is on the deny list: Autopilot never opens it")
        }
        do {
            let opened = try await workspace.openApp(named: app)
            if let id = opened.bundleID, DeniedApps.isDenied(id) { return ToolResult.fail("DENIED", "\(opened.name) is on the deny list") }
            return ToolResult.json(["opened": .string(opened.name), "bundle_id": opened.bundleID.map { .string($0) } ?? .null,
                                    "activated": false])
        } catch {
            return ToolResult.fail("OPEN_FAILED", (error as? AppleEventError)?.message ?? error.localizedDescription)
        }
    }
}

struct DocumentsOpenTool: AutopilotTool {
    let name = "documents_open"
    let description = "Open a file inside the allowed folders in its app, or in the app given by bundle identifier. The app is not brought to the front."
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.localReversible
    /// The action class (PRD 8.2); fixed in code.
    func actionClass(for input: JSON) -> ActionClass? { .writeLocal }
    let workspace: any WorkspaceOpening
    var inputSchema: JSON {
        Schema.object([("path", Schema.string("Absolute path of the file or folder.")),
                       ("app", Schema.string("Bundle identifier of the app to open it with, or null for the default app.", nullable: true))])
    }

    func describe(input: JSON) -> String {
        let args = ToolArgs(input)
        let name = (args.string("path") as NSString?)?.lastPathComponent ?? "a file"
        return "Open \(name)\(args.string("app").map { " with \($0)" } ?? "")"
    }

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        let args = ToolArgs(input)
        guard let raw = args.string("path"), let url = PathGuard(scope: scope.scope).resolve(raw) else {
            return ToolResult.fail("NOT_ALLOWED", PathGuard.outside)
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return ToolResult.fail("NOT_FOUND", "\(ToolText.shortPath(url)) does not exist") }
        if let app = args.string("app"), DeniedApps.isDenied(app) { return ToolResult.fail("DENIED", "\(app) is on the deny list") }
        do {
            try await workspace.openDocument(url, withAppBundleID: args.string("app"))
            return ToolResult.json(["opened": .string(url.path), "activated": false], links: [url.path])
        } catch {
            return ToolResult.fail("OPEN_FAILED", (error as? AppleEventError)?.message ?? error.localizedDescription)
        }
    }
}

struct URLsOpenTool: AutopilotTool {
    let name = "urls_open"
    let description = "Open a web page (http or https) in the default browser, in the background. A URL with a query string or fragment asks the user first, because data in a URL can leave the Mac."
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.localReversible
    /// The action class (PRD 8.2); fixed in code.
    func actionClass(for input: JSON) -> ActionClass? { .readWeb }
    let workspace: any WorkspaceOpening
    var inputSchema: JSON { Schema.object([("url", Schema.string("The http or https URL."))]) }

    /// The parsed URL when it is a plain web address without credentials.
    static func webURL(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    func effect(for input: JSON) -> ToolEffect {
        guard let url = Self.webURL(ToolArgs(input).string("url")) else { return effect }
        let hasData = (url.query?.isEmpty == false) || (url.fragment?.isEmpty == false)
        return hasData ? .outward : effect
    }

    func describe(input: JSON) -> String { "Open \(ToolArgs(input).string("url") ?? "a web page")" }

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        guard let url = Self.webURL(ToolArgs(input).string("url")) else {
            return ToolResult.fail("INVALID_URL", "only plain http and https addresses can be opened")
        }
        do {
            try await workspace.openURL(url)
            return ToolResult.json(["opened": .string(url.absoluteString), "activated": false], links: [url.absoluteString])
        } catch {
            return ToolResult.fail("OPEN_FAILED", error.localizedDescription)
        }
    }
}

struct ShortcutsRunTool: AutopilotTool {
    let name = "shortcuts_run"
    let description = "Run one of the user's Shortcuts by name, optionally with text input. A Shortcut can do anything, so the user is always asked first and sees the name and input."
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.outward
    /// The action class (PRD 8.2); fixed in code.
    func actionClass(for input: JSON) -> ActionClass? { .runShortcut }
    let processes: any ProcessRunning
    var inputSchema: JSON {
        Schema.object([("name", Schema.string("Exact name of the Shortcut.")),
                       ("input", Schema.string("Text to pass as input, or null.", nullable: true))])
    }

    func describe(input: JSON) -> String {
        let args = ToolArgs(input)
        let inputText = args.rawString("input").map { " with the input \"\(ToolText.truncate($0, to: 200).text)\"" } ?? ""
        return "Run the Shortcut \"\(args.string("name") ?? "")\"\(inputText)"
    }

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        let args = ToolArgs(input)
        guard let name = args.string("name") else { return ToolResult.fail("INVALID_INPUT", "name is required") }
        var arguments = ["run", name]
        var standardInput: Data?
        if let text = args.rawString("input") {
            // `-i -` reads the input from standard input: no temporary file to clean up.
            arguments += ["--input-path", "-"]
            standardInput = Data(text.utf8)
        }
        do {
            let result = try await processes.run("/usr/bin/shortcuts", arguments, standardInput: standardInput)
            guard result.status == 0 else {
                let reason = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
                return ToolResult.fail("RUN_FAILED", reason.isEmpty ? "shortcuts exited with \(result.status)" : reason)
            }
            let output = ToolText.truncate(result.standardOutput, to: 4000)
            return ToolResult.untrusted(["ran": .string(name), "output": .string(output.text), "truncated": .bool(output.truncated)],
                                        source: "shortcut: \(name)")
        } catch is CancellationError {
            return ToolResult.fail("CANCELLED", "stopped")
        } catch {
            return ToolResult.fail("RUN_FAILED", error.localizedDescription)
        }
    }
}
