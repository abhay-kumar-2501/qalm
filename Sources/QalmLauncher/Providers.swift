import AppKit
import QalmCore

// MARK: Shared helpers

/// One snapshot, then done. An empty snapshot finishes without yielding, which clears the rows.
@MainActor func singleSnapshot(_ items: [CommandItem]) -> AsyncStream<[CommandItem]> {
    AsyncStream { continuation in
        if !items.isEmpty { continuation.yield(items) }
        continuation.finish()
    }
}

/// Runs `body` as a task owned by the stream; the host cancelling its consumer cancels the task.
@MainActor func producedStream(
    _ body: @escaping @MainActor (AsyncStream<[CommandItem]>.Continuation) async -> Void
) -> AsyncStream<[CommandItem]> {
    let (stream, continuation) = AsyncStream<[CommandItem]>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let task = Task { @MainActor in
        await body(continuation)
        continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
}

@MainActor enum Actions {
    /// Writes text to the general pasteboard (tests pass a private one) and tells the clipboard
    /// monitor it was qalm' own write (C6).
    static func copy(_ text: String, guard pasteboardGuard: PasteboardGuard, to name: NSPasteboard.Name = .general) {
        let pasteboard = NSPasteboard(name: name)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboardGuard.markOwnWrite(changeCount: pasteboard.changeCount)
    }

    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Action-panel info of the common secondaries.
    static let revealInfo = CommandActionInfo(symbol: "folder", shortcut: ["⌘", "↩"])
    static let copyPathInfo = CommandActionInfo(symbol: "doc.on.doc")
}

// MARK: Apps

@MainActor final class AppsProvider: CommandProvider {
    let id = "launcher.apps"
    let feature = FeatureID.launcher
    private let index: AppIndex
    private let maxResults = 6
    /// Bundle IDs of running apps, read once per query.
    private let runningBundleIDs: @MainActor () -> Set<String>

    init(index: AppIndex, runningBundleIDs: @escaping @MainActor () -> Set<String> = LauncherPreviews.runningBundleIDs) {
        self.index = index
        self.runningBundleIDs = runningBundleIDs
    }

    /// Yields the matches now and again whenever the app list changes (Spotlight finishes
    /// gathering, an app is installed), until the host cancels the query.
    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !isReservedPrefixQuery(text) else { return singleSnapshot([]) }
        // A one-time lookup (a suggestion being re-run) gets one snapshot and a finished stream,
        // so the host can tell "gone" from "slow".
        if query.once { return singleSnapshot(items(for: text)) }
        let changes = index.changes()
        return producedStream { [weak self] continuation in
            guard let self else { return }
            continuation.yield(self.items(for: text))
            for await _ in changes {
                guard !Task.isCancelled else { return }
                continuation.yield(self.items(for: text))
            }
        }
    }

    private func items(for text: String) -> [CommandItem] {
        let ranked = Ranking.rankApps(query: text, apps: index.apps, limit: maxResults)
        guard !ranked.isEmpty else { return [] }
        let running = runningBundleIDs()
        return ranked.map { entry in
            let url = entry.app.url
            let isRunning = entry.app.bundleID.map(running.contains) ?? false
            return CommandItem(
                id: "\(id):\(entry.app.bundleID ?? entry.app.path)",
                title: entry.app.name,
                subtitle: entry.app.path,
                icon: .fileIcon(url),
                score: entry.score,
                action: { _ in
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = true
                    _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
                    return .dismiss
                },
                secondary: [("Reveal in Finder", { _ in Actions.reveal(url); return .dismiss })],
                accessory: isRunning ? .text("Running") : nil,
                preview: .app(url),
                secondaryInfo: [Actions.revealInfo])
        }
    }
}

// MARK: Files

@MainActor final class FilesProvider: CommandProvider {
    let id = "launcher.files"
    let feature = FeatureID.launcher
    static let minimumCharacters = 2
    private let fileSearch: any FileSearching
    private let pasteboardGuard: PasteboardGuard
    private let debounce: Duration
    private let home: URL
    private let now: @MainActor () -> Date

    init(fileSearch: any FileSearching, pasteboardGuard: PasteboardGuard,
         debounce: Duration = .milliseconds(120),
         home: URL = FileManager.default.homeDirectoryForCurrentUser,
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.fileSearch = fileSearch
        self.pasteboardGuard = pasteboardGuard
        self.debounce = debounce
        self.home = home
        self.now = now
    }

    nonisolated static func predicate(for text: String) -> String {
        "kMDItemDisplayName == \"*\(PredicateText.escape(text))*\"cd"
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        guard text.count >= Self.minimumCharacters, !isReservedPrefixQuery(text) else { return singleSnapshot([]) }
        return producedStream { [self] continuation in
            do { try await Task.sleep(for: debounce) } catch { return }
            let hits = await fileSearch.search(predicate: Self.predicate(for: text), scopes: [home], limit: 30)
            guard !Task.isCancelled else { return }
            let ranked = Ranking.rankFiles(query: text, hits: hits, home: home, limit: 30)
            let date = now()
            let items = ranked.map { makeItem($0.hit, score: $0.score, now: date) }
            if !items.isEmpty { continuation.yield(items) }
        }
    }

    private func makeItem(_ hit: FileHit, score: Double, now: Date) -> CommandItem {
        let url = hit.url
        let pasteboardGuard = pasteboardGuard
        return CommandItem(
            id: "\(id):\(url.path)",
            title: hit.displayName,
            subtitle: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
            icon: .fileIcon(url),
            score: score,
            action: { _ in Actions.open(url); return .dismiss },
            secondary: [
                ("Reveal in Finder", { _ in Actions.reveal(url); return .dismiss }),
                ("Copy Path", { _ in Actions.copy(url.path, guard: pasteboardGuard); return .dismiss }),
            ],
            accessory: LauncherPreviews.fileAccessory(hit, now: now),
            preview: .file(url),
            secondaryInfo: [Actions.revealInfo, Actions.copyPathInfo])
    }
}

// MARK: Calculator and units

@MainActor final class CalculatorProvider: CommandProvider {
    let id = "launcher.calculator"
    let feature = FeatureID.launcher
    private let pasteboardGuard: PasteboardGuard
    private let pasteboardName: NSPasteboard.Name
    private let history: CalcHistoryStore
    private let paster: ResultPaster?
    /// Reads and writes numbers ("1,5" is one and a half in Germany).
    private let locale: Locale

    init(pasteboardGuard: PasteboardGuard, history: CalcHistoryStore, pasteboardName: NSPasteboard.Name = .general,
         paster: ResultPaster? = nil, locale: Locale = .autoupdatingCurrent) {
        self.pasteboardGuard = pasteboardGuard
        self.history = history
        self.pasteboardName = pasteboardName
        self.paster = paster
        self.locale = locale
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        singleSnapshot(items(for: query.text))
    }

    /// The rows for `text`, synchronously (the latency test measures this).
    func items(for rawText: String) -> [CommandItem] {
        let text = rawText.trimmingCharacters(in: .whitespaces)
        if CalcHistory.isHistoryQuery(text) { return historyItems() }
        // "=2+2" is a calculation too.
        let expression = text.hasPrefix("=") ? String(text.dropFirst()).trimmingCharacters(in: .whitespaces) : text
        let ans = history.lastValue
        guard let value = Calculator.evaluate(expression, ans: ans, locale: locale) else { return [] }
        let result = Calculator.format(value, locale: locale)
        let pasteboardGuard = pasteboardGuard
        let pasteboardName = pasteboardName
        let history = history
        let record: @MainActor () -> Void = { history.record(expression: expression, result: result, value: value) }
        var secondary: [(title: String, action: CommandAction)] = []
        var info: [CommandActionInfo] = []
        if let paster {
            secondary.append(paster.secondary(result, then: record))
            info.append(ResultPaster.info)
        }
        return [CommandItem(
            id: "\(id):result",
            title: result,
            subtitle: "\(expression) =",
            icon: .symbol("equal.square"),
            score: Ranking.exactScore,
            action: { _ in
                Actions.copy(result, guard: pasteboardGuard, to: pasteboardName)
                record()
                return .dismiss
            },
            secondary: secondary,
            preview: .answer(AnswerCards.calculator(expression: expression, value: value, ans: ans)),
            secondaryInfo: info)]
    }

    /// `=` alone: the history, newest first. Return copies the result; ⌘Return puts the
    /// expression back in the bar.
    private func historyItems() -> [CommandItem] {
        let pasteboardGuard = pasteboardGuard
        let pasteboardName = pasteboardName
        let entries = history.entries
        guard !entries.isEmpty else {
            return [CommandItem(id: "\(id):history-empty", title: "No calculations yet",
                                subtitle: "Results you copy from the calculator appear here",
                                icon: .symbol("clock"), score: Ranking.exactScore, action: { _ in .keepOpen },
                                group: .commands)]
        }
        return entries.enumerated().map { index, entry in
            CommandItem(
                id: "\(id):history:\(index)",
                title: entry.result,
                subtitle: "\(entry.expression) · \(entry.date.formatted(date: .abbreviated, time: .shortened))",
                icon: .symbol("clock"),
                score: Ranking.exactScore - 0.0001 * Double(index),
                action: { _ in Actions.copy(entry.result, guard: pasteboardGuard, to: pasteboardName); return .dismiss },
                secondary: [("Edit Expression", { _ in .replaceQuery(entry.expression) })],
                group: .commands,
                secondaryInfo: [CommandActionInfo(symbol: "pencil", shortcut: ["⌘", "↩"])])
        }
    }
}

@MainActor final class UnitsProvider: CommandProvider {
    let id = "launcher.units"
    let feature = FeatureID.launcher
    private let pasteboardGuard: PasteboardGuard
    private let pasteboardName: NSPasteboard.Name
    private let history: CalcHistoryStore
    private let paster: ResultPaster?
    /// Reads and writes numbers ("1,5" is one and a half in Germany).
    private let locale: Locale

    init(pasteboardGuard: PasteboardGuard, history: CalcHistoryStore, pasteboardName: NSPasteboard.Name = .general,
         paster: ResultPaster? = nil, locale: Locale = .autoupdatingCurrent) {
        self.pasteboardGuard = pasteboardGuard
        self.history = history
        self.pasteboardName = pasteboardName
        self.paster = paster
        self.locale = locale
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        singleSnapshot(items(for: query.text))
    }

    func items(for rawText: String) -> [CommandItem] {
        let text = rawText.trimmingCharacters(in: .whitespaces)
        guard !isReservedPrefixQuery(text), let conversion = UnitConverter.convert(text, locale: locale) else { return [] }
        let pasteboardGuard = pasteboardGuard
        let pasteboardName = pasteboardName
        let history = history
        let resultText = conversion.resultText
        let record: @MainActor () -> Void = { history.record(expression: text, result: resultText, value: conversion.output) }
        var secondary: [(title: String, action: CommandAction)] = []
        var info: [CommandActionInfo] = []
        if let paster {
            secondary.append(paster.secondary(resultText, then: record))
            info.append(ResultPaster.info)
        }
        return [CommandItem(
            id: "\(id):result",
            title: resultText,
            subtitle: conversion.summary,
            icon: .symbol("arrow.left.arrow.right"),
            score: Ranking.exactScore,
            action: { _ in
                Actions.copy(resultText, guard: pasteboardGuard, to: pasteboardName)
                record()
                return .dismiss
            },
            secondary: secondary,
            preview: .answer(AnswerCards.units(conversion)),
            secondaryInfo: info)]
    }
}

// MARK: Live queries

@MainActor final class LiveQueryProvider: CommandProvider {
    let id = "launcher.livequeries"
    let feature = FeatureID.launcher
    /// "Save as Live Query…" puts this in the field; a name typed after it saves the query.
    nonisolated static let namePrefix = "save query "
    /// A pending capture older than this is forgotten.
    static let captureLifetime: TimeInterval = 600

    private let store: LiveQueryStore
    private let fileSearch: any FileSearching
    private let windows: LiveQueryWindows
    private let pasteboardGuard: PasteboardGuard
    private let debounce: Duration
    private let home: URL
    private let now: @MainActor () -> Date
    /// The filter "Save as Live Query…" captured in this bar session, waiting for a name.
    private(set) var pending: (query: ParsedLiveQuery, at: Date)?

    init(store: LiveQueryStore, fileSearch: any FileSearching, windows: LiveQueryWindows,
         pasteboardGuard: PasteboardGuard,
         debounce: Duration = .milliseconds(120),
         home: URL = FileManager.default.homeDirectoryForCurrentUser,
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.store = store
        self.fileSearch = fileSearch
        self.windows = windows
        self.pasteboardGuard = pasteboardGuard
        self.debounce = debounce
        self.home = home
        self.now = now
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        expirePending(emptyQuery: text.isEmpty)
        if let pending, let name = Self.typedName(query.text) {
            return singleSnapshot([namingItem(pending.query, name: name)])
        }
        if let filter = LiveQueryParser.filterText(from: text) { return builder(filter: filter) }
        guard !text.isEmpty, !isReservedPrefixQuery(text) else { return singleSnapshot([]) }
        return singleSnapshot(savedItems(matching: text))
    }

    /// The name after `save query ` (nil when the text does not start with it). Pure.
    nonisolated static func typedName(_ text: String) -> String? {
        let trimmedLeading = String(text.drop { $0 == " " })
        let lower = trimmedLeading.lowercased()
        let bare = namePrefix.trimmingCharacters(in: .whitespaces)
        if lower == bare { return "" }
        guard lower.hasPrefix(namePrefix) else { return nil }
        return String(trimmedLeading.dropFirst(namePrefix.count)).trimmingCharacters(in: .whitespaces)
    }

    /// The capture belongs to one bar session: an empty query (the bar opened again, or the
    /// field was cleared) or ten minutes end it.
    private func expirePending(emptyQuery: Bool) {
        guard let pending else { return }
        if emptyQuery || now().timeIntervalSince(pending.at) > Self.captureLifetime { self.pending = nil }
    }

    // MARK: Saved queries

    func savedItems(matching text: String) -> [CommandItem] {
        var scored: [(LiveQuery, Double)] = []
        for query in store.queries {
            if let score = Ranking.commandScore(query: text, title: query.name) { scored.append((query, score)) }
        }
        scored.sort { $0.1 > $1.1 }
        let windows = windows
        return scored.map { saved, score in
            CommandItem(
                id: "\(id):\(saved.id.uuidString)",
                title: saved.name,
                subtitle: "Live query",
                icon: .symbol("magnifyingglass.circle"),
                score: score,
                action: { _ in windows.open(saved); return .dismiss },
                preview: Self.factsPreview(name: saved.name, summary: nil, predicate: saved.predicate, scopes: saved.scopes))
        }
    }

    // MARK: Builder (`? kind:pdf modified:7d`)

    private func builder(filter: String) -> AsyncStream<[CommandItem]> {
        if filter.isEmpty {
            return singleSnapshot([noteItem(key: "hint", title: "Live query",
                                            subtitle: "Type filters: kind:pdf  name:report  modified:7d  tag:red  in:~/Documents  or any word")])
        }
        let parsed: ParsedLiveQuery
        switch LiveQueryParser.parse(filter, home: home) {
        case .failure(let error):
            return singleSnapshot([noteItem(key: "error", title: "Live query", subtitle: error.message)])
        case .success(let value):
            parsed = value
        }
        let saveItem = makeSaveItem(parsed)
        return producedStream { [self] continuation in
            continuation.yield([saveItem])
            do { try await Task.sleep(for: debounce) } catch { return }
            let hits = await fileSearch.search(predicate: parsed.predicate, scopes: parsed.scopes, limit: 30)
            guard !Task.isCancelled else { return }
            continuation.yield([saveItem] + resultItems(hits, parsed: parsed))
        }
    }

    private func noteItem(key: String, title: String, subtitle: String) -> CommandItem {
        CommandItem(id: "\(id):\(key)", title: title, subtitle: subtitle, icon: .symbol("magnifyingglass.circle"),
                    score: 0.95, action: { _ in .keepOpen })
    }

    private func makeSaveItem(_ parsed: ParsedLiveQuery) -> CommandItem {
        CommandItem(id: "\(id):save", title: "Save as Live Query…", subtitle: parsed.summary,
                    icon: .symbol("plus.magnifyingglass"), score: 0.95,
                    action: { [weak self] _ in self?.capture(parsed) ?? .dismiss },
                    preview: Self.factsPreview(name: nil, summary: parsed.summary, predicate: parsed.predicate,
                                               scopes: parsed.scopes))
    }

    private func resultItems(_ hits: [FileHit], parsed: ParsedLiveQuery) -> [CommandItem] {
        let pasteboardGuard = pasteboardGuard
        return hits.enumerated().map { index, hit in
            let url = hit.url
            return CommandItem(
                id: "\(id):hit:\(url.path)",
                title: hit.displayName,
                subtitle: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                icon: .fileIcon(url),
                score: 0.9 - 0.005 * Double(index),
                action: { _ in Actions.open(url); return .dismiss },
                secondary: [
                    ("Save as Live Query…", { [weak self] _ in self?.capture(parsed) ?? .dismiss }),
                    ("Reveal in Finder", { _ in Actions.reveal(url); return .dismiss }),
                    ("Copy Path", { _ in Actions.copy(url.path, guard: pasteboardGuard); return .dismiss }),
                ],
                preview: .file(url),
                secondaryInfo: [CommandActionInfo(symbol: "plus.magnifyingglass", shortcut: ["⌘", "↩"]),
                                CommandActionInfo(symbol: "folder"), Actions.copyPathInfo])
        }
    }

    // MARK: In-bar naming

    /// "Save as Live Query…": keeps the filter for this bar session and asks for a name in the
    /// field itself (no alert, no activation).
    func capture(_ parsed: ParsedLiveQuery) -> CommandOutcome {
        pending = (parsed, now())
        return .replaceQuery(Self.namePrefix)
    }

    private func namingItem(_ parsed: ParsedLiveQuery, name: String) -> CommandItem {
        let preview = Self.factsPreview(name: name.isEmpty ? nil : name, summary: parsed.summary,
                                        predicate: parsed.predicate, scopes: parsed.scopes)
        guard !name.isEmpty else {
            return CommandItem(id: "\(id):name", title: "Type a name for the live query", subtitle: parsed.summary,
                               icon: .symbol("plus.magnifyingglass"), score: Ranking.exactScore,
                               action: { _ in .keepOpen }, preview: preview)
        }
        return CommandItem(id: "\(id):name", title: "Save live query as \u{2018}\(name)\u{2019}", subtitle: parsed.summary,
                           icon: .symbol("plus.magnifyingglass"), score: Ranking.exactScore,
                           action: { [weak self] _ in
                               guard let self else { return .dismiss }
                               self.store.add(name: name, predicate: parsed.predicate, scopes: parsed.scopes)
                               self.pending = nil
                               return .dismiss
                           },
                           preview: preview)
    }

    /// The filter as label–value rows.
    static func factsPreview(name: String?, summary: String?, predicate: String, scopes: [URL]) -> CommandPreview {
        var rows: [CommandFact] = []
        if let summary { rows.append(CommandFact("Filter", summary)) }
        let folders = scopes.isEmpty ? "Home folder"
            : scopes.map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: ", ")
        rows.append(CommandFact("Searches", folders))
        rows.append(CommandFact("Spotlight query", predicate))
        rows.append(CommandFact("Updates", "Live, as files change"))
        return .facts(title: name ?? "New live query", symbol: "magnifyingglass.circle", rows: rows)
    }
}
