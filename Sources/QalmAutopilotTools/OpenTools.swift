import AppKit
import Foundation
import QalmCore
import UniformTypeIdentifiers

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
        var name = nameOrBundleID.lowercased()
        if name.hasSuffix(".app") { name.removeLast(4) }
        return bundleIDs.contains(nameOrBundleID) || names.contains(name)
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
            return ToolResult.fail("DENIED", "\(app) is on the deny list: a background task never opens it")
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

    /// Apps that run whatever file they are handed: opening even a text file with one can run it.
    /// Compared lowercased.
    static let runnerBundleIDs: Set<String> = ["com.apple.terminal", "com.googlecode.iterm2", "com.apple.scripteditor2",
                                               "com.apple.automator", "com.apple.shortcuts", "com.apple.installer",
                                               "com.apple.automator.runner", "com.apple.applescriptutility",
                                               "org.python.pythonlauncher", "dev.warp.warp-stable", "dev.warp.warp",
                                               "net.kovidgoyal.kitty", "com.mitchellh.ghostty", "org.alacritty", "io.alacritty",
                                               "com.apple.jarlauncher", "com.github.wez.wezterm", "co.zeit.hyper"]
    static let runnerNames: Set<String> = ["terminal", "iterm", "iterm2", "script editor", "automator", "shortcuts", "installer",
                                           "python launcher", "warp", "kitty", "ghostty", "alacritty", "jar launcher",
                                           "wezterm", "hyper"]

    static func isScriptRunner(_ app: String) -> Bool {
        var id = OpenFileClassifier.normalizedName(app)
        if id.hasSuffix(".app") { id.removeLast(4) }
        if runnerBundleIDs.contains(id) || runnerNames.contains(id) || id.hasPrefix("com.apple.automator.") { return true }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app),
              let info = Bundle(url: url)?.infoDictionary else { return false }
        return declaresRunnerRole(info)
    }

    /// True when an app's Info.plist takes scripts or executables in a role other than Editor (a
    /// terminal's Shell role, a launcher's Viewer role): handing it any file may run it. Editors
    /// (VS Code, BBEdit) declare scripts as Editor and stay allowed.
    static func declaresRunnerRole(_ info: [String: Any]) -> Bool {
        let runnable: [UTType] = [.script, .shellScript, .unixExecutable, .executable, .pythonScript, .appleScript,
                                  UTType("com.sun.java-archive")].compactMap { $0 }
        let entries = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        return entries.contains { entry in
            let role = entry["CFBundleTypeRole"] as? String ?? "Viewer"
            guard role == "Shell" || role == "Viewer" else { return false }
            let types = (entry["LSItemContentTypes"] as? [String] ?? []).compactMap { UTType($0) }
            let exts = entry["CFBundleTypeExtensions"] as? [String] ?? []
            return types.contains { type in runnable.contains { type.conforms(to: $0) } }
                || exts.contains { OpenFileClassifier.scriptExtensions.contains($0.lowercased()) }
        }
    }

    /// Web browsers, compared lowercased: exact ids, and prefixes where there are channels.
    static let browserBundleIDs: Set<String> = ["com.apple.safari", "com.apple.safaritechnologypreview", "company.thebrowser.browser",
                                                "com.kagi.kagimacos", "com.operasoftware.opera", "com.vivaldi.vivaldi",
                                                "com.duckduckgo.macos.browser", "org.torproject.torbrowser"]
    static let browserPrefixes = ["com.google.chrome", "org.mozilla.", "com.microsoft.edgemac", "com.brave.browser",
                                  "com.operasoftware.", "com.vivaldi.", "org.chromium.", "com.duckduckgo."]
    static let browserNames: Set<String> = ["safari", "safari technology preview", "chrome", "google chrome", "chromium", "firefox",
                                            "edge", "microsoft edge", "brave", "brave browser", "arc", "opera", "vivaldi", "orion",
                                            "duckduckgo", "tor browser"]
    /// What a browser may be handed: passive documents it cannot run as script (an allowlist).
    static let browserPassiveExtensions: Set<String> = ["pdf", "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tif", "tiff",
                                                        "bmp", "txt", "md", "csv", "json", "mp3", "m4a", "wav", "mp4", "mov"]

    static func isListedBrowser(_ app: String) -> Bool {
        var id = OpenFileClassifier.normalizedName(app)
        if id.hasSuffix(".app") { id.removeLast(4) }
        return browserBundleIDs.contains(id) || browserNames.contains(id) || browserPrefixes.contains { id.hasPrefix($0) }
    }

    /// A browser: listed, or any app declaring the http/https scheme (Zen, LibreWolf, ...). An app
    /// that cannot be found counts as one (fail closed).
    /// A script runner. A known browser (listed, or one whose Info.plist takes web links) is judged
    /// by the passive-document rule instead: browsers often list script types as Viewer.
    func isRunner(_ app: String) -> Bool {
        var id = OpenFileClassifier.normalizedName(app)
        if id.hasSuffix(".app") { id.removeLast(4) }
        if Self.runnerBundleIDs.contains(id) || Self.runnerNames.contains(id) || id.hasPrefix("com.apple.automator.") { return true }
        if Self.isListedBrowser(app) || workspace.handlesWebURLs(bundleID: app) == true { return false }
        return Self.isScriptRunner(app)
    }

    func isBrowser(_ app: String) -> Bool {
        Self.isListedBrowser(app) || workspace.handlesWebURLs(bundleID: app) ?? true
    }

    /// True when the file would go to a browser (the given `app`, or with none the file's default
    /// app, unknown counting as a browser) and its name or, through symlinks, its target's name is
    /// not on the passive allowlist.
    func isRiskyInBrowser(_ path: String, app: String?) -> Bool {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let passive = [url, url.resolvingSymlinksInPath()].allSatisfy {
            Self.browserPassiveExtensions.contains(OpenFileClassifier.normalizedExtension($0.lastPathComponent))
        }
        if passive { return false }
        if let app { return isBrowser(app) }
        return workspace.defaultAppHandlesWebURLs(for: url) ?? true
    }

    /// Defence in depth: a code-running name, a script-running app, or a browser handed anything
    /// but a passive document needs the user even before `run` refuses it.
    func effect(for input: JSON) -> ToolEffect {
        let args = ToolArgs(input)
        let path = args.string("path") ?? ""
        let name = (path as NSString).lastPathComponent
        if OpenFileClassifier.isCodeRunningName(name) != nil || args.string("app").map(isRunner) == true
            || isRiskyInBrowser(path, app: args.string("app")) { return .outward }
        return effect
    }

    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        let args = ToolArgs(input)
        guard let raw = args.string("path"), let url = PathGuard(scope: scope.scope).resolve(raw) else {
            return ToolResult.fail("NOT_ALLOWED", PathGuard.outside)
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return ToolResult.fail("NOT_FOUND", "\(ToolText.shortPath(url)) does not exist") }
        if let app = args.string("app"), DeniedApps.isDenied(app) { return ToolResult.fail("DENIED", "\(app) is on the deny list") }
        // H1: Autopilot never opens a file that can run code, nor any file with an app that runs it.
        let handOff = "A background task never opens this kind of file; open it yourself if you trust it."
        if let app = args.string("app"), isRunner(app) {
            return ToolResult.fail("HANDOFF", "\(app) runs the files it opens. \(handOff)")
        }
        if isRiskyInBrowser(url.path, app: args.string("app")) {
            return ToolResult.fail("HANDOFF", "A background task opens only PDFs, pictures and plain text in a browser. \(handOff)")
        }
        switch OpenFileClassifier.classify(fileURL: url) {
        case .document: break
        case .risky(_, let reason): return ToolResult.fail("HANDOFF", "\(reason) \(handOff)")
        case .missing: return ToolResult.fail("NOT_FOUND", "\(ToolText.shortPath(url)) does not exist")
        }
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
