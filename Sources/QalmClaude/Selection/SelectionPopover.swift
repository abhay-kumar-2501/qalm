import AppKit
import QalmCore
import Observation
import SwiftUI

enum SelectionAction: Equatable, Sendable {
    case explain, rewrite, summarize, fixGrammar
    case ask(String)

    static let quickActions: [SelectionAction] = [.explain, .rewrite, .summarize, .fixGrammar]

    /// Quick action for a number key: 1 Explain, 2 Rewrite, 3 Summarize, 4 Fix grammar.
    static func quickAction(forKey key: Character) -> SelectionAction? {
        guard let digit = key.wholeNumberValue, (1...quickActions.count).contains(digit) else { return nil }
        return quickActions[digit - 1]
    }

    /// The key that runs this quick action ("1" to "4"); nil for Ask.
    var keyEquivalent: Character? {
        Self.quickActions.firstIndex(of: self).flatMap { Character("\($0 + 1)") }
    }

    /// Rewrite and Fix grammar return a changed version of the text, so a word diff makes sense.
    var offersChangeView: Bool { self == .rewrite || self == .fixGrammar }

    var symbol: String {
        switch self {
        case .explain: return "text.magnifyingglass"
        case .rewrite: return "pencil.and.outline"
        case .summarize: return "list.bullet.rectangle"
        case .fixGrammar: return "checkmark.seal"
        case .ask: return "questionmark.bubble"
        }
    }
    /// Selections longer than this use the default model instead of Haiku.
    static let haikuCharacterLimit = 4_000

    var title: String {
        switch self {
        case .explain: return "Explain"
        case .rewrite: return "Rewrite"
        case .summarize: return "Summarize"
        case .fixGrammar: return "Fix grammar"
        case .ask: return "Ask…"
        }
    }

    var instruction: String {
        switch self {
        case .explain: return "Explain the selected text clearly and briefly."
        case .rewrite: return "Rewrite the selected text to be clearer and more natural. Keep its meaning, language and tone. Output only the rewritten text."
        case .summarize: return "Summarize the selected text in a few sentences."
        case .fixGrammar: return "Fix spelling, grammar and punctuation in the selected text. Change nothing else. Output only the corrected text."
        case .ask(let question): return question
        }
    }

    /// `claude-haiku-5-5` unless the selection exceeds 4,000 characters or the action is Ask…,
    /// then the default model.
    func model(selectionLength: Int, defaultModel: ClaudeModel) -> ClaudeModel {
        if case .ask = self { return defaultModel }
        return selectionLength > Self.haikuCharacterLimit ? defaultModel : .haiku
    }

    func userContent(selection: String) -> [JSON] {
        [["type": "text", "text": .string("\(instruction)\n\n<selected_text>\n\(selection)\n</selected_text>")]]
    }
}

@Observable @MainActor final class SelectionModel {
    enum Phase: Equatable { case choosing, unavailable(String), streaming, done, failed(String) }

    var phase: Phase = .choosing {
        didSet { if phase != oldValue { onPhaseChange(phase) } }
    }
    var preview = ""
    var result = ""
    var askText = ""
    var isAsking = false
    var status: String?
    var offerClipboard = false
    var hasKey = true
    /// The action that produced `result` (decides the change view and the Replace emphasis).
    private(set) var lastAction: SelectionAction?
    /// Token sums for the latest action (E7).
    private(set) var usage = Usage()
    /// Estimated cost of the latest action in US dollars.
    private(set) var cost: Double = 0
    /// The model the latest action ran on.
    private(set) var modelUsed: ClaudeModel?
    /// "Show changes" for Rewrite and Fix grammar.
    var showsChanges = false
    /// True only when the latest reply ended normally. A stopped, cut-off or failed reply is
    /// partial text, so Replace stays off for it.
    private(set) var replyComplete = false

    @ObservationIgnored var selection: CapturedSelection?
    @ObservationIgnored private let client: AnthropicClient
    @ObservationIgnored private let context: AppContext
    @ObservationIgnored private let defaultModel: () -> ClaudeModel
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored var closePanel: () -> Void = {}
    /// The panel sets its frame once per phase change (never animated with the content).
    @ObservationIgnored var onPhaseChange: (Phase) -> Void = { _ in }
    /// "Open in chat" (2.5): moves the selection into the chat panel as a quoted block.
    @ObservationIgnored var openInChat: (String) -> Void = { _ in }
    @ObservationIgnored private var focusedAtOpen: AXUIElement?

    init(client: AnthropicClient, context: AppContext, defaultModel: @escaping () -> ClaudeModel) {
        self.client = client
        self.context = context
        self.defaultModel = defaultModel
    }

    func load(_ captured: Result<CapturedSelection, SelectionFailure>, hasKey: Bool) {
        self.hasKey = hasKey
        result = ""
        status = nil
        isAsking = false
        askText = ""
        resetRun()
        focusedAtOpen = SelectionReader.focusedElement()
        switch captured {
        case .success(let selection):
            setSelection(selection)
        case .failure(let failure):
            selection = nil
            offerClipboard = SelectionReader.clipboardText() != nil
            switch failure {
            case .accessibilityNotGranted:
                offerClipboard = false
                phase = .unavailable("qalm needs Accessibility permission to read the selected text.")
            case .nothingSelectedFallbackOff:
                phase = .unavailable("No selected text could be read from this app. (The ⌘C copy fallback is off in Settings.)")
            case .fallbackFailed(let message):
                phase = .unavailable("No selected text could be read. \(message)")
            }
        }
    }

    private func setSelection(_ selection: CapturedSelection) {
        self.selection = selection
        let flat = selection.text.replacingOccurrences(of: "\n", with: " ")
        preview = flat.count > 160 ? String(flat.prefix(160)) + "…" : flat
        phase = .choosing
    }

    func useClipboard() {
        guard let text = SelectionReader.clipboardText() else { return }
        setSelection(CapturedSelection(text: text, source: .clipboard, element: focusedAtOpen,
                                       targetApp: NSWorkspace.shared.frontmostApplication))
    }

    func run(_ action: SelectionAction) {
        guard let selection, hasKey else { return }
        if case .ask(let q) = action, q.trimmingCharacters(in: .whitespaces).isEmpty { return }
        task?.cancel()
        result = ""
        status = nil
        replyComplete = false
        phase = .streaming
        let model = action.model(selectionLength: selection.text.count, defaultModel: defaultModel())
        resetRun()
        lastAction = action
        modelUsed = model
        let engine = ChatEngine(client: client, toolBox: nil, system: Prompts.selectionSystem)
        engine.onEvent = { [weak self] event in self?.handle(event) }
        task = Task { [weak self] in
            let outcome = await engine.send(userContent: action.userContent(selection: selection.text), model: model)
            guard let self, !Task.isCancelled else { return }
            switch outcome {
            case .completed: self.replyComplete = true; self.phase = .done
            case .cutOff: self.phase = .done; self.status = "The response was cut off, so Replace is off."
            case .refused: self.result = ""; self.phase = .failed("Claude declined to respond to this text.")
            case .cancelled: self.phase = .done; self.status = Self.stoppedStatus
            case .roundLimit: self.phase = .done; self.status = "The response did not finish, so Replace is off."
            case .failed(let error):
                if error == .missingKey { self.hasKey = false }
                self.phase = .failed(error.userMessage)
            }
        }
    }

    func handle(_ event: EngineEvent) {
        switch event {
        case .textDelta(let text):
            result += text
        case .usage(let requestUsage, let requestModel):
            usage = usage.adding(requestUsage)
            cost += context.settings.get(.autopilotPriceTable).cost(of: requestUsage, model: requestModel.rawValue)
            modelUsed = requestModel
        case .requestStarted, .toolStarted, .toolFinished:
            break
        }
    }

    static let stoppedStatus = "Stopped, so Replace is off."

    /// Replace writes the reply into the other app, so only a finished reply may be used.
    var canReplace: Bool {
        phase == .done && replyComplete && !result.isEmpty && selection != nil
    }

    private func resetRun() {
        replyComplete = false
        usage = Usage()
        cost = 0
        modelUsed = nil
        lastAction = nil
        showsChanges = false
    }

    /// Whether the change view applies: Rewrite or Fix grammar, finished, with a result.
    var offersChangeView: Bool {
        guard phase == .done, !result.isEmpty, let lastAction else { return false }
        return lastAction.offersChangeView
    }

    /// "Haiku · $0.0004" once usage arrived.
    var costCaption: String? {
        guard let modelUsed, usage != Usage() else { return nil }
        let amount = cost > 0 && cost < 0.00005 ? "< $0.0001" : String(format: "$%.4f", cost)
        return "\(modelUsed.displayName) · \(amount)"
    }

    func stop() {
        task?.cancel()
        task = nil
        if phase == .streaming {
            replyComplete = false
            phase = .done
            if !result.isEmpty { status = Self.stoppedStatus }
        }
    }

    func copy() {
        PasteboardWriter.write(result, guard: context.pasteboardGuard)
        status = "Copied."
    }

    /// Copies any text (code blocks in the result), marked as qalm's own write.
    func copy(text: String) {
        PasteboardWriter.write(text, guard: context.pasteboardGuard)
    }

    func replace() {
        guard canReplace, let selection else { return }
        let text = result
        let context = self.context
        closePanel()
        Task {
            let outcome = await SelectionReader.replace(selection, with: text, context: context)
            if case .failed(let message) = outcome { context.log.info("Replace fell back: \(message)", category: "claude") }
        }
    }

    func moveToChat() {
        guard let text = selection?.text else { return }
        cancelAll()
        openInChat(text)
    }

    func cancelAll() {
        task?.cancel()
        task = nil
    }
}
