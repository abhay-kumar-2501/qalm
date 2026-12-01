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
    private var colorCard: ColorCardPresenter?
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
        context.hotkeys.declare(HotkeyDescriptor(id: "capture.colorPicker", title: "Colour picker", feature: .capture,
                                                 defaultCombo: nil), handler: { [weak self] in self?.pickColor() })
        context.hotkeys.declare(HotkeyDescriptor(id: "capture.snippets", title: "Snippets", feature: .capture,
                                                 defaultCombo: nil), handler: { [weak self] in self?.showSnippets() })
    }

    public func start() {
        guard ocr == nil else { return }
        snippetStore.load()
        let recognizer = VisionTextRecognizer()
        let commandBar = context.commandBar
        let store = snippetStore
        let extras = OCRCardExtras(
            // The Ask Claude row of the command bar takes the text from the field.
            askClaude: { text in commandBar.show(prefill: OCRText.oneLine(text)) },
            saveSnippet: { text in Self.saveOCRSnippet(text, in: store) })
        let overlay = OCROverlay(settings: context.settings, recognizer: recognizer, extras: extras)
        let ocr = OCRService(context: context, grabber: ScreenCaptureKitGrabber(), selector: overlay, recognizer: recognizer)
        let colors = ColorPickerService(context: context)
        let colorCard = ColorCardPresenter(copy: { [weak colors] hex, format in colors?.copy(hex: hex, format: format) })
        colors.onPicked = { [weak colors, weak colorCard] hex, format in
            colorCard?.show(recent: colors?.recent ?? [hex], hex: hex, copied: format, makeKey: false)
        }
        let inserter = SnippetInserter(context: context)
        self.ocr = ocr
        self.colors = colors
        self.colorCard = colorCard
        self.inserter = inserter
        let hotkeys = context.hotkeys
        let provider = CaptureCommandProvider(
            store: snippetStore,
            recentColors: { [weak colors] in colors?.recent ?? [] },
            runOCR: { [weak self] in self?.runOCR() },
            pickColor: { [weak self] format in self?.pickColor(format: format) },
            copyColor: { [weak colors] hex, format in colors?.copy(hex: hex, format: format) },
            insert: { [weak inserter] snippet, target, paste in await inserter?.insert(snippet, target: target, paste: paste) },
            showColorCard: { [weak self] hex in self?.showColorCard(hex: hex) },
            shortcut: { id in hotkeys.state(of: HotkeyID(rawValue: id)).combo.map { [$0.displayString] } })
        self.provider = provider
        registerVerbs()
    }

    public func stop() {
        ocr?.cancel()
        ocr = nil
        colorCard?.close()
        colorCard = nil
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
        menuTargets = [ocrAction, colorAction]
        return [(ocrAction, "Text from Screen", "text.viewfinder"), (colorAction, "Pick Color", "eyedropper")].map { action, title, symbol in
            let item = NSMenuItem(title: title, action: #selector(CaptureMenuAction.run), keyEquivalent: "")
            item.target = action
            item.representedObject = action
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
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

    /// "Recent colours" from the command bar: the card, key (the user asked for it).
    func showColorCard(hex: String? = nil) {
        guard let colors, let colorCard else { return }
        let recent = colors.recent
        guard let first = hex ?? recent.first else { return }
        if context.commandBar.isVisible { context.commandBar.hide() }
        colorCard.show(recent: recent, hex: first, copied: nil, makeKey: true)
    }

    /// Saves recognised text as a snippet named after its first words, keyword `ocr`, `ocr2`, …
    /// Returns the status line for the card.
    static func saveOCRSnippet(_ text: String, in store: SnippetStore) -> String {
        let snippet = Snippet(name: snippetName(for: text), keyword: freeKeyword(among: store.snippets),
                              text: String(text.prefix(SnippetLimits.maxTextLength)))
        do {
            try store.save(snippet)
            return "Saved as snippet ;\(snippet.keyword)"
        } catch let problem as SnippetValidationError {
            return problem.message
        } catch {
            return "The snippet could not be saved."
        }
    }

    static func snippetName(for text: String) -> String {
        let words = OCRText.oneLine(text).split(separator: " ").prefix(6).joined(separator: " ")
        let name = words.isEmpty ? "Text from screen" : words
        return String(name.prefix(SnippetLimits.maxNameLength))
    }

    static func freeKeyword(among snippets: [Snippet]) -> String {
        let used = Set(snippets.map(\.keyword))
        if !used.contains("ocr") { return "ocr" }
        var n = 2
        while used.contains("ocr\(n)") { n += 1 }
        return "ocr\(n)"
    }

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
                case .copiedImage: return .done("Copied the image.")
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
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        context.pasteboardGuard.markOwnWrite(changeCount: pasteboard.changeCount)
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
    private let showColorCard: @MainActor @Sendable (String?) -> Void
    private let shortcut: @MainActor @Sendable (String) -> [String]?
    private let now: @Sendable () -> Date

    init(store: SnippetStore, recentColors: @escaping @MainActor @Sendable () -> [String],
         runOCR: @escaping @MainActor @Sendable () -> Void,
         pickColor: @escaping @MainActor @Sendable (ColorFormat) -> Void,
         copyColor: @escaping @MainActor @Sendable (String, ColorFormat) -> Void,
         insert: @escaping @MainActor @Sendable (Snippet, NSRunningApplication?, Bool) async -> Void,
         showColorCard: @escaping @MainActor @Sendable (String?) -> Void = { _ in },
         shortcut: @escaping @MainActor @Sendable (String) -> [String]? = { _ in nil },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.recentColors = recentColors
        self.runOCR = runOCR
        self.pickColor = pickColor
        self.copyColor = copyColor
        self.insert = insert
        self.showColorCard = showColorCard
        self.shortcut = shortcut
        self.now = now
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
        let ocrTitles = ["Text from screen", "ocr", "read text from screen", "screen text"]
        if let best = ocrTitles.compactMap({ FuzzyMatcher.score(query: query, candidate: $0)?.score }).max() {
            items.append(ocrItem(score: min(0.9, best)))
        }
        let colorTitles = ["Pick colour", "colour picker", "color", "eyedropper", "recent colours"]
        if let best = colorTitles.compactMap({ FuzzyMatcher.score(query: query, candidate: $0)?.score }).max() {
            items.append(pickItem(score: min(0.9, best)))
            let recent = recentColors()
            if let first = recent.first {
                let show = showColorCard
                items.append(CommandItem(
                    id: "capture:colors", title: "Recent colours",
                    subtitle: "\(recent.count) \(recent.count == 1 ? "colour" : "colours"); ← → in the card",
                    icon: .symbol("swatchpalette"), score: min(0.86, best),
                    action: { context in
                        context.host.hide()
                        show(nil)
                        return .dismiss
                    },
                    accessory: .swatch(first), preview: .color(hex: first)))
            }
            for (index, hex) in recent.enumerated() {
                items.append(recentItem(hex, score: min(0.85, best) - 0.01 * Double(index + 1)))
            }
        }
        return items
    }

    private func ocrItem(score: Double) -> CommandItem {
        let runOCR = self.runOCR
        let keys = shortcut("capture.ocr")
        return CommandItem(
            id: "capture:ocr", title: "Text from screen", subtitle: "Freeze the screen, click a line or drag over text",
            icon: .symbol("text.viewfinder"), score: score,
            action: { context in
                context.host.hide()
                runOCR()
                return .dismiss
            },
            accessory: keys.map { .shortcut($0) },
            preview: .facts(title: "Text from screen", symbol: "text.viewfinder", rows: [
                CommandFact("Shortcut", keys?.joined() ?? "None (Settings › Shortcuts)"),
                CommandFact("Select", "Click a line, drag, or press A for all"),
                CommandFact("Needs", "Screen Recording"),
                CommandFact("Privacy", "The frozen frame is never saved or sent"),
            ]),
            status: "Detected text lights up; the card shows what was read")
    }

    private func pickItem(score: Double) -> CommandItem {
        let pick = pickColor
        let others = ColorFormat.allCases.filter { $0 != .hex }
        let secondary = others.map { format -> (title: String, action: CommandAction) in
            let action: CommandAction = { context in
                context.host.hide()
                pick(format)
                return .dismiss
            }
            return (title: "Pick as \(format.title)", action: action)
        }
        let keys = shortcut("capture.colorPicker")
        return CommandItem(
            id: "capture:color", title: "Pick colour", subtitle: "Copies #RRGGBB; ⌘K for other formats",
            icon: .symbol("eyedropper"), score: score,
            action: { context in
                context.host.hide()
                pick(.hex)
                return .dismiss
            }, secondary: secondary,
            accessory: keys.map { .shortcut($0) },
            preview: .facts(title: "Pick colour", symbol: "eyedropper", rows: [
                CommandFact("Copies", "#RRGGBB, or a format from ⌘K"),
                CommandFact("Then", "A colour card with formats and contrast"),
                CommandFact("Permission", "None: the system loupe"),
            ]),
            secondaryInfo: others.map { _ in CommandActionInfo(symbol: "eyedropper") })
    }

    private func recentItem(_ hex: String, score: Double) -> CommandItem {
        let copy = copyColor
        let show = showColorCard
        let others = ColorFormat.allCases.filter { $0 != .hex }
        var secondary = others.map { format -> (title: String, action: CommandAction) in
            let action: CommandAction = { _ in
                copy(hex, format)
                return .dismiss
            }
            return (title: "Copy as \(format.title)", action: action)
        }
        secondary.append((title: "Show in the colour card", action: { context in
            context.host.hide()
            show(hex)
            return .dismiss
        }))
        var info = others.map { _ in CommandActionInfo(symbol: "doc.on.doc") }
        info.append(CommandActionInfo(symbol: "swatchpalette"))
        let color = RGBColor(hex: hex)
        return CommandItem(
            id: "capture:color:\(hex)", title: hex,
            subtitle: color.map { "Recent colour · \(ColorFormat.rgb.string(for: $0))" } ?? "Recent colour",
            icon: .symbol("swatchpalette"), score: score,
            action: { _ in
                copy(hex, .hex)
                return .dismiss
            }, secondary: secondary,
            accessory: .swatch(hex), preview: .color(hex: hex), secondaryInfo: info)
    }

    private func snippetItems(filter: String) -> [CommandItem] {
        let insert = self.insert
        let date = now()
        return SnippetSearch.matches(store.snippets, query: filter).map { match in
            let snippet = match.snippet
            let paste: CommandAction = { context in
                let target = context.targetApp
                context.host.hide()
                await insert(snippet, target, true)
                return .dismiss
            }
            return CommandItem(
                id: "capture:snippet:\(snippet.id.uuidString)", title: snippet.name,
                subtitle: Self.preview(snippet.text), icon: .symbol("text.append"),
                score: match.score,
                action: paste,
                // ⌘↩ copies (as before); ⇧↩ is the bar's paste key, which is what Return does here.
                secondary: [(title: "Copy without pasting", action: { context in
                    context.host.hide()
                    await insert(snippet, nil, false)
                    return .dismiss
                }), (title: "Paste into the app", action: paste)],
                group: .snippets,
                accessory: .shortcut([";\(snippet.keyword)"]),
                preview: .text(SnippetExpander.previewText(snippet.text, now: date), language: ""),
                secondaryInfo: [CommandActionInfo(symbol: "doc.on.doc", shortcut: ["⌘", "↩"]),
                                CommandActionInfo(symbol: "doc.on.clipboard", shortcut: ["⇧", "↩"])])
        }
    }

    static func preview(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count > 60 ? String(flat.prefix(60)) + "…" : flat
    }
}
