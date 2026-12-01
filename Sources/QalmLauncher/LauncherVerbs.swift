import Foundation
import QalmCore

/// The launcher's verbs (3.7). None asks for confirmation: callers decide from `effect`.
@MainActor enum LauncherVerbs {
    static let runScript = "launcher.runScript"
    static let openQuicklink = "launcher.openQuicklink"
    static let openApp = "launcher.openApp"

    static func all(scripts: ScriptsController, quicklinks: QuicklinksProvider, apps: AppIndex,
                    workspace: any WorkspaceOpening) -> [Verb] {
        [
            Verb(id: runScript, title: "Run a script command", feature: .launcher,
                 parameters: [VerbParameter(name: "script", title: "Script", kind: .text),
                              VerbParameter(name: "arguments", title: "Arguments", kind: .text, isRequired: false)],
                 // A script keeps its flag: dangerous (or unknown) is destructive, anything else outward.
                 effect: { params in scripts.verbEffect(named: params["script"]?.text) },
                 describe: { params in
                     let name = params["script"]?.text ?? ""
                     guard let entry = scripts.catalog.find(name) else { return "No script command named \"\(name)\"." }
                     if let refusal = entry.refusal { return "\(entry.title) is refused: \(refusal.reason)." }
                     let args = params["arguments"]?.text ?? ""
                     return "Runs \(entry.title)" + (args.isEmpty ? "." : " with \(args).")
                 },
                 run: { params, _ in
                     await scripts.runAsVerb(named: params["script"]?.text ?? "", arguments: params["arguments"]?.text)
                 }),
            Verb(id: openQuicklink, title: "Open a quicklink", feature: .launcher,
                 parameters: [VerbParameter(name: "keyword", title: "Keyword", kind: .text),
                              VerbParameter(name: "arguments", title: "Arguments", kind: .text, isRequired: false)],
                 effect: .outward,
                 describe: { params in
                     "Opens the quicklink \(params["keyword"]?.text ?? "")"
                         + ((params["arguments"]?.text).map { " with \($0)." } ?? ".")
                 },
                 run: { params, _ in
                     await quicklinks.open(keyword: params["keyword"]?.text ?? "", arguments: params["arguments"]?.text)
                 }),
            Verb(id: openApp, title: "Open an app", feature: .launcher,
                 parameters: [VerbParameter(name: "app", title: "App name", kind: .text)],
                 effect: .benign,
                 describe: { params in
                     let name = params["app"]?.text ?? ""
                     return bestApp(named: name, in: apps.apps).map { "Opens \($0.name)." } ?? "No app named \"\(name)\"."
                 },
                 run: { params, _ in
                     let name = params["app"]?.text ?? ""
                     guard let app = bestApp(named: name, in: apps.apps) else { return .failed("No app named \"\(name)\".") }
                     return await workspace.openApplication(at: app.url) ? .done("Opened \(app.name).")
                                                                         : .failed("Could not open \(app.name).")
                 }),
        ]
    }

    /// An exact (case-insensitive) name, else the best fuzzy match.
    static func bestApp(named name: String, in apps: [AppEntry]) -> AppEntry? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let exact = apps.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) { return exact }
        return Ranking.rankApps(query: trimmed, apps: apps, limit: 1).first?.app
    }
}
