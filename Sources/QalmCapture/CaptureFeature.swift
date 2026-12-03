import AppKit
import QalmCore
import SwiftUI

/// Create & capture (spec 10.4, 10.5, 10.15): text from screen, the colour picker and the
/// snippets library. Everything is user-initiated; nothing here runs until the user acts.
@MainActor public final class CaptureFeature: FeatureModule {
    public static let id: FeatureID = .capture

    private let context: AppContext
    private let snippetStore: SnippetStore
    private var ocr: OCRService?
    private var colors: ColorPickerService?
    private var inserter: SnippetInserter?
    private var provider: CaptureCommandProvider?
    private var menuTargets: [CaptureMenuAction] = []

    public convenience init(context: AppContext) {
        self.init(context: context, snippetStore: SnippetStore(fileURL: context.settingsDirectory.appendingPathComponent("snippets.json"), log: context.log))
    }

    init(context: AppContext, snippetStore: SnippetStore) {
        self.context = context
        self.snippetStore = snippetStore
        // No default bindings (2.1): each is a command-bar command and can be bound in Settings > Shortcuts.
        context.hotkeys.declare(HotkeyDescriptor(id: "capture.ocr", title: "Text from screen", feature: .capture,
                                                 defaultCombo: nil), handler: { [weak self] in self?.runOCR() })
        context.hotkeys.declare(HotkeyDescriptor(id: "capture.colorPicker", title: "Color picker", feature: .capture,
                                                 defaultCombo: nil), handler: { [weak self] in self?.pickColor() })
        context.hotkeys.declare(HotkeyDescriptor(id: "capture.snippets", title: "Snippets", feature: .capture,
                                                 defaultCombo: nil), handler: { [weak self] in self?.showSnippets() })
    }

    public func start() {
        guard ocr == nil else { return }
        snippetStore.load()
        let ocr = OCRService(context: context, grabber: ScreenCaptureKitGrabber(), selector: OCROverlay())
        let colors = ColorPickerService(context: context)
        let inserter = SnippetInserter(context: context)
        self.ocr = ocr
        self.colors = colors
        self.inserter = inserter
        let provider = CaptureCommandProvider(
            store: snippetStore,
            recentColors: { [weak colors] in colors?.recent ?? [] },
            runOCR: { [weak self] in self?.runOCR() },
            pickColor: { [weak self] format in self?.pickColor(format: format) },
            copyColor: { [weak colors] hex, format in colors?.copy(hex: hex, format: format) },
            insert: { [weak inserter] snippet, target, paste in await inserter?.insert(snippet, target: target, paste: paste) })
        self.provider = provider
        registerVerbs()
    }

    public func stop() {
        ocr?.cancel()
        ocr = nil
        colors = nil
        inserter = nil
        provider = nil
        menuTargets = []
        context.verbs.unregisterAll(for: .capture)
    }

    public var commandProviders: [any CommandProvider] { provider.map { [$0] } ?? [] }

    public func makeSettingsView() -> AnyView? {
        AnyView(CaptureSettingsView(store: snippetStore, settings: context.settings))
    }

    public func menuItems() -> [NSMenuItem] {
        let ocrAction = CaptureMenuAction { [weak self] in self?.runOCR() }
        let colorAction = CaptureMenuAction { [weak self] in self?.pickColor() }
        let snippetsAction = CaptureMenuAction { [weak self] in self?.showSnippets() }
        menuTargets = [ocrAction, colorAction, snippetsAction]
        let rows: [(CaptureMenuAction, String, String, HotkeyID)] = [
            (ocrAction, "Text from Screen", "text.viewfinder", "capture.ocr"),
            (colorAction, "Color Picker", "eyedropper", "capture.colorPicker"),
            (snippetsAction, "Snippets", "text.append", "capture.snippets"),
        ]
        return rows.map { action, title, symbol, hotkey in
            let item = NSMenuItem(title: title, action: #selector(CaptureMenuAction.run), keyEquivalent: "")
            item.target = action
            item.representedObject = action
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            MenuShortcut.decorate(item, hotkey: hotkey, registry: context.hotkeys)
            return item
        }
    }

    // MARK: Actions

    func runOCR() {
        guard let ocr else { return }
        if context.commandBar.isVisible { context.commandBar.hide() }
        Task { await ocr.run() }
    }

    func pickColor(format: ColorFormat = .hex) {
        if context.commandBar.isVisible { context.commandBar.hide() }
        colors?.pick(format: format)
    }

    func showSnippets() { context.commandBar.show(prefill: ";") }

    // MARK: Verbs (3.7)

    private func registerVerbs() {
        let verbs = context.verbs
        // Both open an interface the user must act in (drag a rectangle, click a pixel), so an
        // automation cannot capture anything unattended.
        verbs.register(Verb(
            id: "capture.ocr", title: "Text from screen", feature: .capture, effect: .benign,
            describe: { _ in "Freeze the screen, let you drag over text, and copy it to the clipboard." },
            run: { [weak self] _, _ in
                guard let ocr = self?.ocr else { return .failed("feature is off") }
                switch await ocr.run() {
                case .copied(let count): return .done("Copied \(count) characters.")
                case .noText: return .done("No text found.")
                case .cancelled: return .declined
                case .notPermitted: return .failed("Screen Recording is not allowed.")
                case .failed(let message): return .failed(message)
                }
            }))
        verbs.register(Verb(
            id: "capture.pickColor", title: "Pick a colour", feature: .capture,
            parameters: [VerbParameter(name: "format", title: "Format", kind: .choice(ColorFormat.allCases.map(\.rawValue)),
                                       isRequired: false)],
            effect: .benign,
            describe: { _ in "Open the colour loupe and copy the colour you click." },
            run: { [weak self] params, _ in
                guard let self, let colors = self.colors else { return .failed("feature is off") }
                let format = params["format"]?.choice.flatMap(ColorFormat.init(rawValue:)) ?? .hex
                let text: String? = await withCheckedContinuation { continuation in
                    colors.pick(format: format) { continuation.resume(returning: $0) }
                }
                return text.map { .done("Copied \($0).") } ?? .declined
            }))
        // Replaces the clipboard without the user touching it in this moment, so it is `destructive`
        // and an automation asks for trust before it runs.
        let store = snippetStore
        verbs.register(Verb(
            id: "capture.copySnippet", title: "Copy a snippet", feature: .capture,
            parameters: [VerbParameter(name: "name", title: "Snippet name or keyword", kind: .text)],
            effect: .destructive,
            describe: { params in
                let name = params["name"]?.text ?? "a snippet"
                return "Replace the clipboard with the text of \(name)."
            },
            run: { [weak self] params, _ in
                guard let self, let inserter = self.inserter else { return .failed("feature is off") }
                guard let name = params["name"]?.text, let snippet = store.snippet(named: name) else {
                    return .failed("No snippet with that name or keyword.")
                }
                await inserter.insert(snippet, target: nil, paste: false)
                return .done("Copied \(snippet.name).")
            }))
    }
}

@MainActor final class CaptureMenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run() { handler() }
}

/// Puts a snippet's expanded text on the pasteboard (marked as qalm's own write) and, when asked,
/// pastes it into the app that was in front. This is the v1 clipboard-history paste path.
@MainActor final class SnippetInserter {
    private let context: AppContext
    private let pasteboard: NSPasteboard
    private let sleep: @Sendable (Duration) async -> Void
    private let sources: SnippetExpander.Sources

    init(context: AppContext, pasteboard: NSPasteboard = .general,
         sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         sources: SnippetExpander.Sources? = nil) {
        self.context = context
        self.pasteboard = pasteboard
        self.sleep = sleep
        // `{clipboard}` reads the pasteboard it is about to replace: read first, write after.
        self.sources = sources ?? SnippetExpander.Sources(clipboard: { [pasteboard] in pasteboard.string(forType: .string) })
    }

    /// The text that was written, for tests.
    @discardableResult
    func insert(_ snippet: Snippet, target: NSRunningApplication?, paste: Bool) async -> String {
        let text = SnippetExpander.expand(snippet.text, sources: sources)
        context.pasteboardGuard.markOwnWrite(changeCount: LocalPasteboard.write(string: text, to: pasteboard, options: .userCopy))
        guard paste else { return text }
        guard context.permissions.status(.accessibility) == .granted else {
            context.notices.show(Notice(
                id: "capture.snippet.copied", title: "Snippet copied",
                message: "Press ⌘V to paste it. Pasting for you needs Accessibility.", symbol: "doc.on.clipboard"))
            return text
        }
        if let target, !target.isActive { target.activate() }
        await sleep(.milliseconds(80))      // let the previous window become key again
        do {
            try context.keystrokes.post(.paste)
        } catch {
            context.log.error("Could not post the paste keystroke", category: "capture")
        }
        return text
    }
}

/// `ocr`, `color`, and `;` for snippets.
@MainActor final class CaptureCommandProvider: CommandProvider {
    let id = "capture"
    let feature: FeatureID = .capture

    private let store: SnippetStore
    private let recentColors: @MainActor @Sendable () -> [String]
    private let runOCR: @MainActor @Sendable () -> Void
    private let pickColor: @MainActor @Sendable (ColorFormat) -> Void
    private let copyColor: @MainActor @Sendable (String, ColorFormat) -> Void
    private let insert: @MainActor @Sendable (Snippet, NSRunningApplication?, Bool) async -> Void

    init(store: SnippetStore, recentColors: @escaping @MainActor @Sendable () -> [String],
         runOCR: @escaping @MainActor @Sendable () -> Void,
         pickColor: @escaping @MainActor @Sendable (ColorFormat) -> Void,
         copyColor: @escaping @MainActor @Sendable (String, ColorFormat) -> Void,
         insert: @escaping @MainActor @Sendable (Snippet, NSRunningApplication?, Bool) async -> Void) {
        self.store = store
        self.recentColors = recentColors
        self.runOCR = runOCR
        self.pickColor = pickColor
        self.copyColor = copyColor
        self.insert = insert
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let items = items(for: query.text)
        return AsyncStream { continuation in
            continuation.yield(items)
            continuation.finish()
        }
    }

    func items(for text: String) -> [CommandItem] {
        if let filter = SnippetSearch.filter(from: text) { return snippetItems(filter: filter) }
        let query = text.trimmingCharacters(in: .whitespaces)
        guard query.count >= 2 else { return [] }
        var items: [CommandItem] = []
        let ocrTitles = ["Text from Screen", "ocr", "read text from screen", "screen text"]
        if let best = ocrTitles.compactMap({ FuzzyMatcher.score(query: query, candidate: $0)?.score }).max() {
            let runOCR = self.runOCR
            items.append(CommandItem(
                id: "capture:ocr", title: "Text from Screen", subtitle: "Drag over text on screen and copy it",
                icon: .symbol("text.viewfinder"), score: min(0.9, best),
                action: { context in
                    context.host.hide()
                    runOCR()
                    return .dismiss
                }))
        }
        let snippetWords = ["snippets", "snippet", "text snippets", "expand text"]
        if let best = snippetWords.compactMap({ FuzzyMatcher.score(query: query, candidate: $0)?.score }).max() {
            items.append(CommandItem(
                id: "capture:snippets", title: "Snippets", subtitle: "Type ; and a name to insert saved text",
                icon: .symbol("text.append"), score: min(0.9, best),
                action: { _ in .replaceQuery(";") }))
        }
        let colorTitles = ["Pick Color", "color picker", "colour picker", "color", "colour", "eyedropper"]
        if let best = colorTitles.compactMap({ FuzzyMatcher.score(query: query, candidate: $0)?.score }).max() {
            let pick = pickColor
            let secondary = ColorFormat.allCases.filter { $0 != .hex }.map { format -> (title: String, action: CommandAction) in
                let action: CommandAction = { context in
                    context.host.hide()
                    pick(format)
                    return .dismiss
                }
                return (title: "Pick as \(format.title)", action: action)
            }
            items.append(CommandItem(
                id: "capture:color", title: "Pick Color", subtitle: "Copies #RRGGBB; ⌘K for other formats",
                icon: .symbol("eyedropper"), score: min(0.9, best),
                action: { context in
                    context.host.hide()
                    pick(.hex)
                    return .dismiss
                }, secondary: secondary))
            let copy = copyColor
            for (index, hex) in recentColors().enumerated() {
                let others = ColorFormat.allCases.filter { $0 != .hex }.map { format -> (title: String, action: CommandAction) in
                    let action: CommandAction = { _ in
                        copy(hex, format)
                        return .dismiss
                    }
                    return (title: "Copy as \(format.title)", action: action)
                }
                items.append(CommandItem(
                    id: "capture:color:\(hex)", title: hex, subtitle: "Recent color",
                    icon: .symbol("swatchpalette"), score: min(0.85, best) - 0.01 * Double(index + 1),
                    action: { _ in
                        copy(hex, .hex)
                        return .dismiss
                    }, secondary: others))
            }
        }
        return items
    }

    private func snippetItems(filter: String) -> [CommandItem] {
        let insert = self.insert
        return SnippetSearch.matches(store.snippets, query: filter).map { match in
            let snippet = match.snippet
            return CommandItem(
                id: "capture:snippet:\(snippet.id.uuidString)", title: snippet.name,
                subtitle: ";\(snippet.keyword)  \(Self.preview(snippet.text))", icon: .symbol("text.append"),
                score: match.score,
                action: { context in
                    let target = context.targetApp
                    context.host.hide()
                    await insert(snippet, target, true)
                    return .dismiss
                },
                secondary: [(title: "Copy without pasting", action: { context in
                    context.host.hide()
                    await insert(snippet, nil, false)
                    return .dismiss
                })])
        }
    }

    static func preview(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count > 60 ? String(flat.prefix(60)) + "…" : flat
    }
}
