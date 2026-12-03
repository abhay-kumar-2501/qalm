import AppKit
import QalmCore

/// Why a run needs the `.destructive` confirmation (10.13). Empty means it does not.
struct ScriptDanger: Equatable, Sendable {
    enum HashStatus: Equatable, Sendable { case known, new, changed }

    var confirmRequested: Bool
    var hashStatus: HashStatus
    var risks: [ScriptRiskFinding]

    var isDangerous: Bool { confirmRequested || hashStatus != .known || !risks.isEmpty }

    var reasons: [String] {
        var result: [String] = []
        if confirmRequested { result.append("the script asks for confirmation") }
        switch hashStatus {
        case .known: break
        case .new: result.append("it has not run before")
        case .changed: result.append("it changed since it last ran")
        }
        result += risks.map(\.reason)
        return result
    }

    static func assess(_ entry: ScriptEntry, knownHashes: [String: String]) -> ScriptDanger {
        let status: HashStatus
        switch knownHashes[entry.url.path] {
        case nil: status = .new
        case entry.contentHash?: status = .known
        default: status = .changed
        }
        return ScriptDanger(confirmRequested: entry.metadata.needsConfirmation, hashStatus: status, risks: entry.risks)
    }
}

/// Shows the output panel of a run. Tests inject a recorder.
@MainActor protocol ScriptOutputPresenting: AnyObject {
    func show(_ model: ScriptRunModel)
    /// Shows the panel without taking focus (a slow inline script with the Island off).
    func showInBackground(_ model: ScriptRunModel)
    func closeAll()
}

/// Runs script commands: the confirmation, the process, and where the output goes.
@MainActor final class ScriptsController {
    let catalog: ScriptCatalog
    private let runner: any ScriptProcessRunning
    private let settings: any SettingsStoring
    private let confirm: any ConfirmationPresenting
    private let activities: any ActivityPosting
    private let presenter: any ScriptOutputPresenting
    private let pasteboardGuard: PasteboardGuard
    private let pasteboardName: NSPasteboard.Name
    private let environment: [String: String]
    private let inspect: (URL) -> ScriptEntry
    /// First output line of the last inline run, by path, shown in the row.
    private(set) var inlineResults: [String: String] = [:]
    private var running: [UUID: Task<ScriptRunResult, Never>] = [:]
    /// Runs with a model (output and inline scripts), by script path: the command bar row of a
    /// running script stops it.
    private var runningModels: [String: ScriptRunModel] = [:]
    /// Whether the Island shows activities (with it off, a posted activity is dropped).
    private let islandIsListening: @MainActor () -> Bool
    /// An inline script that is still running after this long gets the output panel, so there is
    /// a visible "Running…" state and a Stop button. Quick scripts never show it.
    private let inlineRevealDelay: Duration

    init(catalog: ScriptCatalog, runner: any ScriptProcessRunning, settings: any SettingsStoring,
         confirm: any ConfirmationPresenting, activities: any ActivityPosting,
         presenter: any ScriptOutputPresenting, pasteboardGuard: PasteboardGuard,
         pasteboardName: NSPasteboard.Name = .general,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         inlineRevealDelay: Duration = .milliseconds(600),
         islandIsListening: (@MainActor () -> Bool)? = nil,
         inspect: @escaping (URL) -> ScriptEntry = { ScriptInspector.inspect($0) }) {
        self.inlineRevealDelay = inlineRevealDelay
        self.islandIsListening = islandIsListening ?? { [weak activities] in
            guard let center = activities as? ActivityCenter else { return true }
            return center.observerCount > 0
        }
        self.catalog = catalog
        self.runner = runner
        self.settings = settings
        self.confirm = confirm
        self.activities = activities
        self.presenter = presenter
        self.pasteboardGuard = pasteboardGuard
        self.pasteboardName = pasteboardName
        self.environment = ScriptEnvironment.make(base: environment)
        self.inspect = inspect
    }

    func danger(of entry: ScriptEntry) -> ScriptDanger {
        ScriptDanger.assess(entry, knownHashes: settings.get(.launcherScriptHashes))
    }

    func request(for entry: ScriptEntry, arguments: [String]) -> ScriptRunRequest {
        ScriptRunRequest(executable: entry.url, arguments: arguments,
                         workingDirectory: entry.url.deletingLastPathComponent(),
                         environment: environment, timeout: entry.metadata.timeout)
    }

    // MARK: From the command bar

    /// Re-reads the script, asks for the `.destructive` confirmation when it is dangerous, runs it
    /// and shows the output by its mode. Returns nil when nothing ran.
    @discardableResult
    func runFromUser(_ scanned: ScriptEntry, arguments: [String]) async -> ScriptRunResult? {
        let entry = inspect(scanned.url)
        guard entry.isRunnable, await confirmIfNeeded(entry) else { return nil }
        switch entry.metadata.mode {
        case .output:
            let model = ScriptRunModel(entry: entry, arguments: arguments)
            wire(model)
            presenter.show(model)
            return await execute(model)
        case .inline:
            let model = ScriptRunModel(entry: entry, arguments: arguments)
            wire(model)
            let delay = inlineRevealDelay
            let reveal = Task { @MainActor [weak self, weak model] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self, let model, model.isRunning else { return }
                self.showRunning(model)
            }
            let result = await execute(model)
            reveal.cancel()
            inlineResults[entry.url.path] = result.succeeded ? result.firstLine : result.statusText
            return result
        case .silent:
            let result = await runTracked(request(for: entry, arguments: arguments))
            postActivity(for: entry, result: result)
            return result
        }
    }

    /// True when the script may run: it is not dangerous, or the user confirmed. A confirmed run
    /// stores the script's hash, so an unchanged, otherwise harmless script runs without asking.
    private func confirmIfNeeded(_ entry: ScriptEntry) async -> Bool {
        let danger = danger(of: entry)
        guard danger.isDangerous else { return true }
        guard await confirm.confirm(confirmation(for: entry, danger: danger)) else { return false }
        var hashes = settings.get(.launcherScriptHashes)
        hashes[entry.url.path] = entry.contentHash
        settings.set(.launcherScriptHashes, hashes)
        return true
    }

    func confirmation(for entry: ScriptEntry, danger: ScriptDanger) -> ConfirmationRequest {
        let path = (entry.url.path as NSString).abbreviatingWithTildeInPath
        return ConfirmationRequest(
            title: "Run \"\(entry.title)\"?",
            message: "This script needs a look before it runs: " + danger.reasons.joined(separator: "; ") + ".",
            detail: "\(path)\n\n\(entry.head)",
            confirmTitle: "Run Script",
            style: .destructive)
    }

    private func wire(_ model: ScriptRunModel) {
        let pasteboardGuard = pasteboardGuard
        let pasteboardName = pasteboardName
        model.onCopy = { [weak model] in
            guard let model else { return }
            Actions.copy(model.output, guard: pasteboardGuard, to: pasteboardName)
        }
        model.onRerun = { [weak self, weak model] in
            guard let self, let model, !model.isRunning else { return }
            Task { @MainActor in _ = await self.rerun(model) }
        }
        model.onStop = { [weak model] in model?.stop() }
        model.onPanelClosed = { [weak self, weak model] in
            // Closed while running: it keeps running, and the Island (or the command bar row)
            // can still stop it.
            guard let self, let model, model.isRunning, self.islandIsListening() else { return }
            self.postRunning(model)
        }
    }

    static func runningActivityID(_ entry: ScriptEntry) -> String { "\(entry.activityID).running" }

    /// A run that is taking a while, shown without taking focus: an Island activity with Stop
    /// and Show output, or (Island off) the output panel ordered front but not key.
    private func showRunning(_ model: ScriptRunModel) {
        if islandIsListening() {
            postRunning(model)
        } else {
            presenter.showInBackground(model)
        }
    }

    private func postRunning(_ model: ScriptRunModel) {
        let presenter = presenter
        activities.post(Activity(
            id: Self.runningActivityID(model.entry), kind: .notice, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: "terminal", tint: .accent), readout: .text("…"),
            title: model.entry.title, subtitle: "Running…",
            actions: [
                ActivityAction(id: "stop", title: "Stop", symbol: "stop.fill") { [weak model] in model?.stop() },
                ActivityAction(id: "show", title: "Show output", symbol: "text.alignleft") { [weak model] in
                    guard let model else { return }
                    model.panelClosed = false
                    presenter.show(model)
                },
            ]))
    }

    /// The model of a script that is running now, for its command bar row.
    func runningModel(for entry: ScriptEntry) -> ScriptRunModel? {
        runningModels[entry.url.path].flatMap { $0.isRunning ? $0 : nil }
    }

    /// Re-run from the panel: the same confirmation rules as a first run.
    func rerun(_ model: ScriptRunModel) async -> ScriptRunResult? {
        let entry = inspect(model.entry.url)
        guard entry.isRunnable else {
            model.fail("The script can no longer run: \(entry.refusal?.reason ?? "unknown").")
            return nil
        }
        guard await confirmIfNeeded(entry) else { return nil }
        model.entry = entry
        return await execute(model)
    }

    private func execute(_ model: ScriptRunModel) async -> ScriptRunResult {
        model.begin()
        let request = request(for: model.entry, arguments: model.arguments)
        let runner = runner
        let task = Task { await runner.run(request) }
        model.task = task
        let id = UUID()
        running[id] = task
        runningModels[model.entry.url.path] = model
        let result = await task.value
        running[id] = nil
        if runningModels[model.entry.url.path] === model { runningModels[model.entry.url.path] = nil }
        activities.end(id: Self.runningActivityID(model.entry))
        model.finish(result)
        // The panel was closed while the script ran: it kept running, so say how it ended.
        if model.panelClosed { postActivity(for: model.entry, result: result) }
        return result
    }

    private func runTracked(_ request: ScriptRunRequest) async -> ScriptRunResult {
        let id = UUID()
        let runner = runner
        let task = Task { await runner.run(request) }
        running[id] = task
        let result = await task.value
        running[id] = nil
        return result
    }

    func postActivity(for entry: ScriptEntry, result: ScriptRunResult) {
        let ok = result.succeeded
        let line = result.firstLine
        activities.post(Activity(
            id: entry.activityID, kind: .notice, lifetime: .transient(seconds: 4),
            glyph: ActivityGlyph(symbol: ok ? "terminal" : "exclamationmark.triangle", tint: ok ? .accent : .warning),
            readout: .text(String(result.statusText.prefix(Activity.maxReadoutCharacters))),
            title: entry.title,
            subtitle: line.isEmpty ? nil : line))
    }

    // MARK: As a verb

    /// The effect class of `launcher.runScript` for a script: `.destructive` when it is dangerous
    /// or unknown, `.outward` otherwise (a script can do anything).
    func verbEffect(named name: String?) -> VerbEffect {
        guard let name, let scanned = catalog.find(name) else { return .destructive }
        let entry = inspect(scanned.url)
        guard entry.isRunnable else { return .destructive }
        return danger(of: entry).isDangerous ? .destructive : .outward
    }

    /// A verb run: never asks for confirmation (the caller decided from `verbEffect`) and never
    /// runs a refused script or one outside the known folders.
    func runAsVerb(named name: String, arguments: String?) async -> VerbOutcome {
        guard let scanned = catalog.find(name) else { return .failed("No script command named \"\(name)\".") }
        let entry = inspect(scanned.url)
        if let refusal = entry.refusal { return .failed("\(entry.title) is refused: \(refusal.reason).") }
        let result = await runTracked(request(for: entry, arguments: ArgumentSplitter.split(arguments ?? "")))
        if entry.metadata.mode == .silent { postActivity(for: entry, result: result) }
        guard result.succeeded else { return .failed("\(entry.title): \(result.statusText)") }
        let line = result.firstLine
        return .done(line.isEmpty ? "\(entry.title) finished." : line)
    }

    func stopAll() {
        running.values.forEach { $0.cancel() }
        running = [:]
        presenter.closeAll()
    }
}

// MARK: Provider

/// Script command rows: typing a script's title (then arguments) or part of it.
@MainActor final class ScriptsProvider: CommandProvider {
    let id = "launcher.scripts"
    let feature = FeatureID.launcher
    private let controller: ScriptsController

    init(controller: ScriptsController) { self.controller = controller }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !isReservedPrefixQuery(text) else { return singleSnapshot([]) }
        controller.catalog.refreshIfNeeded()
        var items: [CommandItem] = []
        for entry in controller.catalog.entries {
            if let (score, arguments) = Self.match(text, title: entry.title) {
                items.append(item(for: entry, score: score, argumentText: arguments))
            }
        }
        items.sort { $0.score > $1.score }
        return singleSnapshot(items)
    }

    /// The title typed in full (case-insensitive) followed by a space or the end: arguments are
    /// the rest. Otherwise a fuzzy match on the title with no arguments.
    nonisolated static func match(_ text: String, title: String) -> (score: Double, arguments: String)? {
        let lowerText = text.lowercased(), lowerTitle = title.lowercased()
        if lowerText == lowerTitle { return (0.97, "") }
        if lowerText.hasPrefix(lowerTitle + " ") {
            return (0.97, String(text.dropFirst(title.count + 1)).trimmingCharacters(in: .whitespaces))
        }
        return Ranking.commandScore(query: text, title: title).map { ($0, "") }
    }

    private func item(for entry: ScriptEntry, score: Double, argumentText: String) -> CommandItem {
        let rowID = "\(id):\(entry.url.path)"
        let controller = controller
        let danger = controller.danger(of: entry)
        let preview = LauncherPreviews.script(entry, danger: danger)
        let reveal: [(title: String, action: CommandAction)] = [("Reveal in Finder", { _ in Actions.reveal(entry.url); return .dismiss })]
        guard entry.isRunnable else {
            return CommandItem(id: rowID, title: entry.title,
                               subtitle: "Refused: \(entry.refusal?.reason ?? "unknown") · \(entry.url.lastPathComponent)",
                               icon: .symbol("nosign"), score: score,
                               action: { _ in NSSound.beep(); return .keepOpen },
                               secondary: reveal,
                               accessory: .tag("Refused", .warning), preview: preview,
                               secondaryInfo: [Actions.revealInfo])
        }
        if let running = controller.runningModel(for: entry) {
            // A script that is running now (its panel may be closed): Return stops it.
            return CommandItem(
                id: rowID, title: entry.title, subtitle: running.isStopping ? "Stopping…" : "Running… · Return stops it",
                icon: .symbol("stop.circle"), score: score,
                action: { [weak running] _ in running?.stop(); return .keepOpen },
                secondary: reveal, accessory: .tag("Running", .caution), preview: preview,
                secondaryInfo: [Actions.revealInfo])
        }
        let arguments = ArgumentSplitter.split(argumentText)
        var subtitle: String
        if let inline = controller.inlineResults[entry.url.path], entry.metadata.mode == .inline {
            subtitle = "→ \(inline)"
        } else if !entry.metadata.arguments.isEmpty, arguments.isEmpty {
            subtitle = "Script · type " + entry.metadata.arguments.map { "<\($0)>" }.joined(separator: " ")
        } else {
            subtitle = "Script · \(entry.url.lastPathComponent)"
        }
        if danger.isDangerous { subtitle += " · asks first" }
        // Tab fills the title in so the arguments can follow.
        let completion = entry.metadata.arguments.isEmpty ? nil : entry.title + " "
        return CommandItem(
            id: rowID, title: entry.title, subtitle: subtitle, icon: .symbol("terminal"), score: score,
            action: { context in
                if entry.metadata.mode == .inline {
                    guard let result = await controller.runFromUser(entry, arguments: arguments) else { return .keepOpen }
                    // Show the first line in the row (query again with the same text), or on the
                    // Island when the bar closed meanwhile (the confirmation takes focus).
                    if context.host.isVisible { return .replaceQuery(context.query.text) }
                    controller.postActivity(for: entry, result: result)
                    return .dismiss
                }
                context.host.hide()
                Task { @MainActor in await controller.runFromUser(entry, arguments: arguments) }
                return .dismiss
            },
            secondary: reveal,
            accessory: danger.isDangerous ? .tag("Asks first", .caution) : nil,
            preview: preview,
            completion: completion,
            secondaryInfo: [Actions.revealInfo])
    }
}
