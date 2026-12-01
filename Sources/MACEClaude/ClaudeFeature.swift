import AppKit
import MACECore
import SwiftUI

/// Claude: chat panel (⌃⌥⌘C), selection actions (⌃⌥⌘A) and the "Ask Claude" command-bar fallback.
@MainActor public final class ClaudeFeature: FeatureModule {
    public static let id: FeatureID = .claude

    /// Shared with the app shell's Settings (model picker). Value is a model id.
    static let modelKey = SettingKey<String>("claude.model", default: ClaudeModel.opus.rawValue)
    /// ⌘C selection fallback. Default off (it briefly replaces and restores the pasteboard).
    static let copyFallbackKey = SettingKey<Bool>("claude.copyFallback", default: false)

    static let chatHotkey: HotkeyID = "claude.chat"
    static let selectionHotkey: HotkeyID = "claude.selection"

    private let context: AppContext
    private let client: AnthropicClient
    private lazy var askProvider = AskClaudeProvider(hasKey: { [weak self] in self?.hasKey() ?? false },
                                                     ask: { [weak self] query in self?.openChat(sending: query) })
    private var isRunning = false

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

    public init(context: AppContext) {
        self.context = context
        self.client = AnthropicClient(secrets: context.secrets)
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.chatHotkey, title: "Claude chat", feature: .claude,
                             defaultCombo: KeyCombo(keyCode: KeyCode.c, modifiers: [.control, .option, .command])),
            handler: { [weak self] in self?.toggleChat() })
        context.hotkeys.declare(
            HotkeyDescriptor(id: Self.selectionHotkey, title: "Claude actions on selected text", feature: .claude,
                             defaultCombo: KeyCombo(keyCode: KeyCode.a, modifiers: [.control, .option, .command])),
            handler: { [weak self] in self?.showSelectionActions() })
    }

    public func start() {
        isRunning = true
        cachedHasKey = nil
        secretObserver = NotificationCenter.default.addObserver(
            forName: .secretStoreDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cachedHasKey = nil }
        }
    }

    public func stop() {
        isRunning = false
        if let secretObserver { NotificationCenter.default.removeObserver(secretObserver) }
        secretObserver = nil
        cachedHasKey = nil
        selectionTask?.cancel()
        selectionTask = nil
        chatModel?.newChat()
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

    public func makeSettingsView() -> AnyView? {
        AnyView(ClaudeSettingsView(settings: context.settings, permissions: context.permissions))
    }

    public func menuItems() -> [NSMenuItem] {
        let chat = MenuAction { [weak self] in self?.openChat() }
        menuTargets = [chat]
        let item = NSMenuItem(title: "Claude Chat", action: #selector(MenuAction.run), keyEquivalent: "")
        item.target = chat
        item.representedObject = chat
        item.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)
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
                              context: context, model: defaultModel)
            panel = FloatingPanel(size: NSSize(width: 460, height: 580), resizable: true, titled: false)
            panel.closesOnResignKey = false
            panel.minSize = NSSize(width: 360, height: 320)
            panel.setContent(ChatView(model: model, close: { [weak panel] in panel?.close() }))
            chatModel = model
            chatPanel = panel
            panel.show(.centeredOnMouseScreen)
        }
        model.refreshState()
        if !panel.isVisible { panel.show(.current) } else { panel.makeKeyAndOrderFront(nil) }
        if let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if model.isBusy { model.stop() }
            model.send(text: query)
        }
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

    private func presentSelection(_ captured: Result<CapturedSelection, SelectionFailure>) {
        let model: SelectionModel
        let panel: FloatingPanel
        if let m = selectionModel, let p = selectionPanel {
            model = m
            panel = p
        } else {
            model = SelectionModel(client: client, context: context, defaultModel: { [weak self] in self?.defaultModel ?? .opus })
            panel = FloatingPanel(size: NSSize(width: 420, height: 200))
            panel.setContent(SelectionView(model: model))
            panel.onClose = { [weak model] in model?.cancelAll() }
            model.closePanel = { [weak panel] in panel?.close() }
            selectionModel = model
            selectionPanel = panel
        }
        model.load(captured, hasKey: hasKey())
        panel.show(.nearMouse)
    }
}

/// "Ask Claude: <query>" as the last command-bar row. Absent with no API key.
@MainActor final class AskClaudeProvider: CommandProvider {
    let id = "claude.ask"
    let feature: FeatureID = .claude
    private let hasKey: () -> Bool
    private let ask: (String) -> Void

    init(hasKey: @escaping () -> Bool, ask: @escaping (String) -> Void) {
        self.hasKey = hasKey
        self.ask = ask
    }

    func items(for query: CommandQuery) -> [CommandItem] {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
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

/// Settings pane, shown under the shell's API key field and model picker.
struct ClaudeSettingsView: View {
    let settings: any SettingsStoring
    let permissions: any PermissionChecking
    @State private var copyFallback = false
    @State private var screenRecording = false

    var body: some View {
        Form {
            Toggle("Use ⌘C to read the selection when Accessibility can't", isOn: $copyFallback)
                .onChange(of: copyFallback) { _, value in settings.set(ClaudeFeature.copyFallbackKey, value) }
            Text("Off by default. When on, MACE briefly copies the selection and then restores your clipboard exactly; the clipboard history does not record it.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Screenshot context") {
                Text(screenRecording ? "Available" : "Needs Screen Recording permission")
                    .foregroundStyle(screenRecording ? Color.secondary : Color.orange)
            }
            Text("Sent to Anthropic only when you act: your messages, the selected text for a selection action, a screenshot when you tick its box, tool results. Clipboard text, Shortcuts, notes and opening apps or scripts ask first.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            copyFallback = settings.get(ClaudeFeature.copyFallbackKey)
            screenRecording = permissions.status(.screenRecording) == .granted
        }
    }
}
