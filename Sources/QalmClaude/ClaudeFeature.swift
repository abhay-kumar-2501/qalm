import AppKit
import QalmCore
import SwiftUI

/// Claude: one key (`claude.invoke`, ⌃⌥A) that opens the selection actions when text is selected
/// and chat otherwise (spec 2.5), the "Ask Claude" command-bar fallback, the `read_telemetry`
/// tool (10.8) and the `claude.ask` verb (10B.3).
///
/// `claude.chat` and `claude.selection` keep their IDs but have no default binding in v2 (2.1);
/// each is a command and can be bound in Settings > Shortcuts. `claude.selection`, when bound, runs
/// the explicit v1 path directly, copy fallback included.
@MainActor public final class ClaudeFeature: FeatureModule, HasUnsavedWork {
    public static let id: FeatureID = .claude

    /// Shared with the app shell's Settings (model picker); defined once in Core. Value is a model id.
    static var modelKey: SettingKey<String> { .claudeModel }
    /// ⌘C selection fallback, defined once in Core. It applies to `claude.selection` and the
    /// chat chip, never to `claude.invoke`'s detection.
    static var copyFallbackKey: SettingKey<Bool> { .claudeCopyFallback }

    static let invokeHotkey: HotkeyID = "claude.invoke"
    static let chatHotkey: HotkeyID = "claude.chat"
    static let selectionHotkey: HotkeyID = "claude.selection"
    static let askVerbID = "claude.ask"

    private let context: AppContext
    private let client: AnthropicClient
    private let reader: any FocusedElementReading
    private let scheduler: any OneShotScheduling
    private lazy var askProvider = AskClaudeProvider(hasKey: { [weak self] in self?.hasKey() ?? false },
                                                     ask: { [weak self] query in self?.openChat(sending: query) },
                                                     openChat: { [weak self] in self?.openChat() })
    private var isRunning = false
    /// Chat panel size (spec 3.1): 480 x 640, resizable down to 400 x 420.
    static let chatSize = NSSize(width: 480, height: 640)
    static let chatMinSize = NSSize(width: 400, height: 420)
    private lazy var island = ClaudeIslandActivity(
        activities: context.activities,
        open: { [weak self] in self?.openChat() },
        stop: { [weak self] in self?.chatModel?.stop() })

    private var chatPanel: FloatingPanel?
    private var chatModel: ChatModel?
    private var selectionPanel: FloatingPanel?
    private var selectionModel: SelectionModel?
    private var selectionTask: Task<Void, Never>?
    private var menuTargets: [MenuAction] = []
    /// Whether an API key is stored. Checked with `SecretStoring.exists` (the key itself is
    /// never read for this) and cleared when the secret store reports a change.
    private var cachedHasKey: Bool?
    private var secretObserver: (any NSObjectProtocol)?

    public convenience init(context: AppContext) {
        self.init(context: context, client: AnthropicClient(secrets: context.secrets),
                  reader: AXFocusedElementReader(), scheduler: RunLoopScheduler())
    }

    init(context: AppContext, client: AnthropicClient, reader: any FocusedElementReading, scheduler: any OneShotScheduling) {
        self.context = context
        self.client = client
        self.reader = reader
        self.scheduler = scheduler
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.invokeHotkey, title: "Claude: selection actions, or chat", feature: .claude,
                             defaultCombo: KeyCombo(keyCode: KeyCode.a, modifiers: [.control, .option])),
            handler: { [weak self] in self?.invoke() })
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.chatHotkey, title: "Claude chat", feature: .claude, defaultCombo: nil),
            handler: { [weak self] in self?.toggleChat() })
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.selectionHotkey, title: "Claude actions on selected text", feature: .claude,
                             defaultCombo: nil),
            handler: { [weak self] in self?.showSelectionActions() })
    }

    public func start() {
        isRunning = true
        cachedHasKey = nil
        secretObserver = NotificationCenter.default.addObserver(
            forName: .secretStoreDidChange, object: nil, queue: .main
        ) { [weak self] note in
            let account = note.userInfo?["account"] as? String
            MainActor.assumeIsolated {
                self?.cachedHasKey = nil
                // A key fixed in Settings clears the chat's "key rejected" screen (only for
                // qalm's own Anthropic key, not other secrets).
                self?.chatModel?.keyDidChange(account: account)
            }
        }
        registerVerbs()
    }

    public func stop() {
        isRunning = false
        context.verbs.unregisterAll(for: .claude)
        if let secretObserver { NotificationCenter.default.removeObserver(secretObserver) }
        secretObserver = nil
        cachedHasKey = nil
        selectionTask?.cancel()
        selectionTask = nil
        chatModel?.newChat()
        chatModel?.telemetryLive.cancel()
        island.tearDown()
        chatPanel?.close()
        chatPanel?.setContent(nil as EmptyView?)
        chatPanel = nil
        chatModel = nil
        selectionModel?.cancelAll()
        selectionPanel?.close()
        selectionPanel?.setContent(nil as EmptyView?)
        selectionPanel = nil
        selectionModel = nil
    }

    public var commandProviders: [any CommandProvider] { [askProvider] }

    /// Switching Claude off closes the chat panel and drops the conversation.
    public var unsavedWorkDescription: String? {
        guard let chatModel, !chatModel.entries.isEmpty else { return nil }
        return "The chat that is open now will be closed and its messages lost."
    }

    public func makeSettingsView() -> AnyView? {
        AnyView(ClaudeSettingsView(settings: context.settings, permissions: context.permissions, hotkeys: context.hotkeys))
    }

    public func menuItems() -> [NSMenuItem] {
        let chat = MenuAction { [weak self] in self?.openChat() }
        menuTargets = [chat]
        let item = NSMenuItem(title: "Claude Chat", action: #selector(MenuAction.run), keyEquivalent: "")
        item.target = chat
        item.representedObject = chat
        item.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)
        MenuShortcut.decorate(item, hotkeys: [Self.chatHotkey, Self.invokeHotkey], registry: context.hotkeys)
        return [item]
    }

    // MARK: Key and settings

    var defaultModel: ClaudeModel {
        ClaudeModel(rawValue: context.settings.get(Self.modelKey)) ?? .opus
    }

    func hasKey() -> Bool {
        if let cachedHasKey { return cachedHasKey }
        let present = context.secrets.exists(account: KeychainStore.anthropicAPIKeyAccount)
        // Cache only while running: the change observer exists only then.
        if isRunning { cachedHasKey = present }
        return present
    }

    // MARK: The one key (2.5)

    var isChatVisible: Bool { chatPanel?.isVisible ?? false }
    var isSelectionVisible: Bool { selectionPanel?.isVisible ?? false }

    /// ⌃⌥A. In order: a visible chat or popover closes (the key toggles); otherwise the focused
    /// element's selection is read through Accessibility (never the ⌘C fallback) and decides
    /// between the popover at the mouse and chat. See `SelectionProbe` for the rules.
    func invoke() {
        guard isRunning else { return }
        if isChatVisible || isSelectionVisible {
            chatPanel?.close()
            selectionPanel?.close()
            return
        }
        selectionTask?.cancel()
        switch SelectionProbe.classify(reader) {
        case .selection(let text):
            let element = (reader as? AXFocusedElementReader)?.element
            presentSelection(.success(CapturedSelection(text: text, source: .accessibility, element: element,
                                                        targetApp: NSWorkspace.shared.frontmostApplication)))
        case .chat(let reason):
            openChat()
            if reason.offersSelectionChip { chatModel?.offerSelectionChip() }
        }
    }

    // MARK: Chat panel

    func toggleChat() {
        guard isRunning else { return }
        if let panel = chatPanel, panel.isVisible, panel.isKeyWindow {
            panel.close()
        } else {
            openChat()
        }
    }

    func openChat(sending query: String? = nil) {
        guard isRunning else { return }
        let model: ChatModel
        let panel: FloatingPanel
        if let existingModel = chatModel, let existingPanel = chatPanel {
            model = existingModel
            panel = existingPanel
        } else {
            model = ChatModel(engine: ChatEngine(client: client, toolBox: ToolBox(context: context)),
                              context: context, model: defaultModel, scheduler: scheduler)
            model.onUseSelection = { [weak self] in self?.useSelectedTextFromChat() }
            model.onRunEnded = { [weak self] end in self?.island.runEnded(end) }
            panel = FloatingPanel(size: Self.chatSize, resizable: true, titled: false)
            panel.closesOnResignKey = false
            panel.minSize = Self.chatMinSize
            panel.setContent(ChatView(model: model, close: { [weak panel] in panel?.close() }))
            panel.onClose = { [weak self, weak model] in
                guard let model else { return }
                model.hideSelectionChip()
                model.telemetryLive.setPanelVisible(false)
                MarkdownRenderCache.shared.removeAll()
                self?.island.panelClosed(isBusy: model.isBusy)
            }
            chatModel = model
            chatPanel = panel
            panel.show(.centeredOnMouseScreen)
        }
        model.refreshState()
        if !panel.isVisible { panel.show(.current) } else { panel.makeKeyAndOrderFront(nil) }
        island.panelShown()
        model.telemetryLive.setPanelVisible(true)
        if let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if model.isBusy { model.stop() }
            model.send(text: query)
        }
    }

    /// The chip's action: the explicit v1 path (copy fallback when the setting is on). The chat
    /// panel steps aside so the app that holds the selection is the one the keystroke reaches.
    private func useSelectedTextFromChat() {
        chatPanel?.close()
        showSelectionActions()
    }

    /// "Open in chat" in the popover: the selection arrives as a quoted block in the input.
    func openChatQuoting(_ text: String) {
        selectionPanel?.close()
        openChat()
        chatModel?.insertQuotedSelection(text)
    }

    // MARK: Selection actions

    func showSelectionActions() {
        guard isRunning else { return }
        selectionTask?.cancel()
        let copyFallback = context.settings.get(Self.copyFallbackKey)
        selectionTask = Task { [weak self] in
            guard let self else { return }
            let captured = await SelectionReader.capture(copyFallback: copyFallback, context: self.context)
            guard !Task.isCancelled, self.isRunning else { return }
            self.presentSelection(captured)
        }
    }

    func presentSelection(_ captured: Result<CapturedSelection, SelectionFailure>) {
        let model: SelectionModel
        let panel: FloatingPanel
        if let m = selectionModel, let p = selectionPanel {
            model = m
            panel = p
        } else {
            model = SelectionModel(client: client, context: context, defaultModel: { [weak self] in self?.defaultModel ?? .opus })
            panel = FloatingPanel(size: NSSize(width: SelectionPanelText.width, height: SelectionPanelText.minHeight))
            panel.setContent(SelectionView(model: model))
            model.onPhaseChange = { [weak self] phase in self?.fitSelectionPanel(to: phase) }
            panel.onClose = { [weak model] in model?.cancelAll() }
            model.closePanel = { [weak panel] in panel?.close() }
            model.openInChat = { [weak self] text in self?.openChatQuoting(text) }
            selectionModel = model
            selectionPanel = panel
        }
        model.load(captured, hasKey: hasKey())
        fitSelectionPanel(to: model.phase)
        panel.show(.nearMouse)
    }

    /// Sets the popover's frame once per phase change, keeping its top edge; the content inside
    /// animates on its own (spec 3.6). Runs after SwiftUI has laid out the new phase.
    private func fitSelectionPanel(to phase: SelectionModel.Phase) {
        Task { @MainActor [weak self] in
            guard let panel = self?.selectionPanel, let host = panel.hostingView else { return }
            let height = SelectionPanelText.height(for: phase, fitting: host.fittingSize.height)
            guard abs(panel.frame.height - height) > 0.5 else { return }
            var frame = panel.frame
            frame.origin.y = frame.maxY - height
            frame.size = NSSize(width: SelectionPanelText.width, height: height)
            panel.setFrame(frame, display: true, animate: false)
        }
    }

    // MARK: Verbs (3.7, 10B.3)

    /// `claude.ask`: a templated prompt, the answer on the Island or as a notification (both through the
    /// Ambient verbs, see `AskRunner`). Outward:
    /// the prompt leaves the Mac. Inside it every tool call asks for confirmation (see `AskRunner`).
    private func registerVerbs() {
        let outputs = AskOutput.allCases.map(\.rawValue)
        let models = [ClaudeModel.haiku, ClaudeModel.opus].map { $0.displayName.lowercased() }
        context.verbs.register(Verb(
            id: Self.askVerbID, title: "Ask Claude", feature: .claude,
            parameters: [
                VerbParameter(name: "prompt", title: "Prompt", kind: .text),
                VerbParameter(name: "output", title: "Show the answer", kind: .choice(outputs), isRequired: false),
                VerbParameter(name: "model", title: "Model", kind: .choice(models), isRequired: false),
            ],
            effect: .outward,
            describe: { params in
                let prompt = AskRunner.shortened(params["prompt"]?.text ?? "")
                let model = params["model"]?.choice ?? "haiku"
                let output = AskOutput(rawValue: params["output"]?.choice ?? "") ?? .island
                return "Send \"\(prompt)\" to Claude (\(model)) and show the answer \(output == .island ? "on the Island" : "as a notification")."
            },
            run: { [weak self] params, verbContext in
                guard let self, self.isRunning else { return .failed("feature is off") }
                let model: ClaudeModel = params["model"]?.choice == "opus" ? .opus : .haiku
                let output = AskOutput(rawValue: params["output"]?.choice ?? "") ?? .island
                let runner = AskRunner(client: self.client, context: self.context)
                return await runner.run(prompt: params["prompt"]?.text ?? "", model: model, output: output,
                                        initiator: verbContext.initiator)
            }))
    }
}

/// "Ask Claude: <query>" as the last command-bar row. Absent with no API key.
@MainActor final class AskClaudeProvider: CommandProvider {
    let id = "claude.ask"
    let feature: FeatureID = .claude
    private let hasKey: () -> Bool
    private let ask: (String) -> Void

    private let openChat: () -> Void
    /// Typed words that find the chat row.
    static let chatWords = ["claude", "chat", "claude chat", "ask"]

    init(hasKey: @escaping () -> Bool, ask: @escaping (String) -> Void, openChat: @escaping () -> Void = {}) {
        self.hasKey = hasKey
        self.ask = ask
        self.openChat = openChat
    }

    /// "Claude Chat" for "claude", "chat" or "ask" (two letters or more).
    func chatItems(for text: String) -> [CommandItem] {
        let word = text.lowercased()
        guard word.count >= 2, Self.chatWords.contains(where: { $0.hasPrefix(word) }) else { return [] }
        let open = openChat
        return [CommandItem(id: "\(id):chat", title: "Claude Chat", subtitle: "Open a chat with Claude",
                            icon: .symbol("sparkle"), score: 0.9,
                            action: { context in
                                context.host.hide()
                                open()
                                return .dismiss
                            })]
    }

    func items(for query: CommandQuery) -> [CommandItem] {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return chatItems(for: text) + askItems(text)
    }

    private func askItems(_ text: String) -> [CommandItem] {
        // `hasKey` is cheap: the feature caches it and refreshes it when the key changes.
        guard !text.isEmpty, hasKey() else { return [] }
        let ask = self.ask
        return [CommandItem(id: "\(id):ask", title: "Ask Claude: \(text)", icon: .symbol("sparkle"),
                            score: 0, isFallback: true,
                            action: { context in
                                context.host.hide()
                                ask(text)
                                return .dismiss
                            })]
    }

    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let items = items(for: query)
        return AsyncStream { continuation in
            continuation.yield(items)
            continuation.finish()
        }
    }
}

/// Target object for status-menu items (NSMenuItem holds its target weakly; the item keeps this
/// alive through `representedObject`).
@MainActor final class MenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run() { handler() }
}

/// Settings pane, shown under the shell's API key field, model picker and copy-fallback toggle
/// (the shell's Claude tab owns `claude.copyFallback` and the two permission rows; this pane does
/// not repeat them).
struct ClaudeSettingsView: View {
    let settings: any SettingsStoring
    let permissions: any PermissionChecking
    let hotkeys: any HotkeyRegistering

    /// The one-key explanation, with the shortcut the user really has (nothing hard-coded).
    /// `shortcut` is nil when the key is cleared or cannot be used: then the command bar is the way in.
    static func introText(shortcut: String?) -> String {
        let how = shortcut.map { "press \($0)" } ?? "open the command bar and type \u{201C}claude\u{201D}"
        return "One key does both: \(how) with text selected for the selection actions, or with nothing selected for chat. In apps that do not expose their selection, chat opens with a \"Use selected text\" chip."
    }

    /// What leaves the Mac, as the settings pane lists it (and the shell's "What leaves the Mac").
    static let whatLeavesTheMac = "Sent to Anthropic only when you act: your messages, the selected text for a selection action, a screenshot when you tick its box, tool results. When you ask about this Mac, a snapshot of its sensor readings (battery, temperatures, CPU, memory, storage, display, network and similar) goes with that answer; serial numbers, the Wi-Fi name and addresses never do. Clipboard text, Shortcuts, notes and opening apps or scripts ask first."

    /// Two notes, no `Form` of their own: the shell's Claude pane (a grouped `Form`) hosts them in a section.
    var body: some View {
        Group {
            Text(Self.introText(shortcut: OnboardingText.shortcut(ClaudeFeature.invokeHotkey, in: hotkeys)))
                .font(.caption).foregroundStyle(.secondary)
            Text(Self.whatLeavesTheMac)
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
