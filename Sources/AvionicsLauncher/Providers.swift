import AppKit
import AvionicsCore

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
    /// monitor it was Avionics' own write (C6).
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
}

/// A query starting with `?` belongs to the live-query builder; other providers stay out of it.
func isLiveQueryRequest(_ text: String) -> Bool {
    text.trimmingCharacters(in: .whitespaces).hasPrefix("?")
}

// MARK: Apps

@MainActor final class AppsProvider: CommandProvider {
    let id = "launcher.apps"
    let feature = FeatureID.launcher
    private let index: AppIndex
    private let maxResults = 6

    init(index: AppIndex) { self.index = index }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !isLiveQueryRequest(text) else { return singleSnapshot([]) }
        let ranked = Ranking.rankApps(query: text, apps: index.apps, limit: maxResults)
        return singleSnapshot(ranked.map { entry in
            let url = entry.app.url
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
                secondary: [("Reveal in Finder", { _ in Actions.reveal(url); return .dismiss })])
        })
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

    init(fileSearch: any FileSearching, pasteboardGuard: PasteboardGuard,
         debounce: Duration = .milliseconds(120),
         home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.fileSearch = fileSearch
        self.pasteboardGuard = pasteboardGuard
        self.debounce = debounce
        self.home = home
    }

    nonisolated static func predicate(for text: String) -> String {
        "kMDItemDisplayName == \"*\(PredicateText.escape(text))*\"cd"
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        guard text.count >= Self.minimumCharacters, !isLiveQueryRequest(text) else { return singleSnapshot([]) }
        return producedStream { [self] continuation in
            do { try await Task.sleep(for: debounce) } catch { return }
            let hits = await fileSearch.search(predicate: Self.predicate(for: text), scopes: [home], limit: 30)
            guard !Task.isCancelled else { return }
            let ranked = Ranking.rankFiles(query: text, hits: hits, home: home, limit: 30)
            let items = ranked.map { makeItem($0.hit, score: $0.score) }
            if !items.isEmpty { continuation.yield(items) }
        }
    }

    private func makeItem(_ hit: FileHit, score: Double) -> CommandItem {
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
            ])
    }
}

// MARK: Calculator and units

@MainActor final class CalculatorProvider: CommandProvider {
    let id = "launcher.calculator"
    let feature = FeatureID.launcher
    private let pasteboardGuard: PasteboardGuard
    private let pasteboardName: NSPasteboard.Name

    init(pasteboardGuard: PasteboardGuard, pasteboardName: NSPasteboard.Name = .general) {
        self.pasteboardGuard = pasteboardGuard
        self.pasteboardName = pasteboardName
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        guard let result = Calculator.formatted(text) else { return singleSnapshot([]) }
        let pasteboardGuard = pasteboardGuard
        let pasteboardName = pasteboardName
        return singleSnapshot([CommandItem(
            id: "\(id):result",
            title: result,
            subtitle: "\(text) =",
            icon: .symbol("equal.square"),
            score: Ranking.exactScore,
            action: { _ in Actions.copy(result, guard: pasteboardGuard, to: pasteboardName); return .dismiss })])
    }
}

@MainActor final class UnitsProvider: CommandProvider {
    let id = "launcher.units"
    let feature = FeatureID.launcher
    private let pasteboardGuard: PasteboardGuard

    init(pasteboardGuard: PasteboardGuard) { self.pasteboardGuard = pasteboardGuard }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        guard let conversion = UnitConverter.convert(text) else { return singleSnapshot([]) }
        let pasteboardGuard = pasteboardGuard
        let resultText = conversion.resultText
        return singleSnapshot([CommandItem(
            id: "\(id):result",
            title: resultText,
            subtitle: conversion.summary,
            icon: .symbol("arrow.left.arrow.right"),
            score: Ranking.exactScore,
            action: { _ in Actions.copy(resultText, guard: pasteboardGuard); return .dismiss })])
    }
}

// MARK: System

@MainActor final class SystemProvider: CommandProvider {
    let id = "launcher.system"
    let feature = FeatureID.launcher
    private let actions: SystemActions

    init(actions: SystemActions) { self.actions = actions }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !isLiveQueryRequest(text) else { return singleSnapshot([]) }
        let actions = actions
        var scored: [(SystemAction, Double)] = []
        for action in SystemAction.allCases {
            if let score = action.score(for: text) { scored.append((action, score)) }
        }
        scored.sort { $0.1 > $1.1 }
        return singleSnapshot(scored.map { action, score in
            CommandItem(
                id: "\(id):\(action.rawValue)",
                title: action.title,
                subtitle: action.subtitle,
                icon: .symbol(action.symbol),
                score: score,
                action: { context in
                    await actions.run(action, host: context.host)
                    return .dismiss
                })
        })
    }
}

// MARK: Live queries

@MainActor protocol NamePrompting: AnyObject {
    /// Asks for a name. nil when the user cancels.
    func askName(suggestion: String) async -> String?
}

@MainActor final class AlertNamePrompter: NamePrompting {
    init() {}

    func askName(suggestion: String) async -> String? {
        let previous = NSWorkspace.shared.frontmostApplication
        let alert = NSAlert()
        alert.messageText = "Save as Live Query"
        alert.informativeText = "Name this query. It will appear in the command bar and update as files change."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = suggestion
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate()
        let response = alert.runModal()
        if let previous, previous != NSRunningApplication.current { previous.activate() }
        guard response == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

@MainActor final class LiveQueryProvider: CommandProvider {
    let id = "launcher.livequeries"
    let feature = FeatureID.launcher
    private let store: LiveQueryStore
    private let fileSearch: any FileSearching
    private let windows: LiveQueryWindows
    private let prompter: any NamePrompting
    private let pasteboardGuard: PasteboardGuard
    private let debounce: Duration
    private let home: URL

    init(store: LiveQueryStore, fileSearch: any FileSearching, windows: LiveQueryWindows,
         prompter: any NamePrompting, pasteboardGuard: PasteboardGuard,
         debounce: Duration = .milliseconds(120),
         home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.store = store
        self.fileSearch = fileSearch
        self.windows = windows
        self.prompter = prompter
        self.pasteboardGuard = pasteboardGuard
        self.debounce = debounce
        self.home = home
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let text = query.text.trimmingCharacters(in: .whitespaces)
        if let filter = LiveQueryParser.filterText(from: text) { return builder(filter: filter) }
        guard !text.isEmpty else { return singleSnapshot([]) }
        return singleSnapshot(savedItems(matching: text))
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
                action: { _ in windows.open(saved); return .dismiss })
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
                    action: { [weak self] context in await self?.save(parsed, host: context.host) ?? .dismiss })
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
                    ("Save as Live Query…", { [weak self] context in
                        await self?.save(parsed, host: context.host) ?? .dismiss
                    }),
                    ("Reveal in Finder", { _ in Actions.reveal(url); return .dismiss }),
                    ("Copy Path", { _ in Actions.copy(url.path, guard: pasteboardGuard); return .dismiss }),
                ])
        }
    }

    func save(_ parsed: ParsedLiveQuery, host: any CommandBarHosting) async -> CommandOutcome {
        host.hide()
        guard let name = await prompter.askName(suggestion: parsed.summary) else { return .dismiss }
        store.add(name: name, predicate: parsed.predicate, scopes: parsed.scopes)
        return .dismiss
    }
}
