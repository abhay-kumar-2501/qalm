import AppKit
import AvionicsCore
import Observation
import SwiftUI

enum SelectionAction: Equatable, Sendable {
    case explain, rewrite, summarize, fixGrammar
    case ask(String)

    static let quickActions: [SelectionAction] = [.explain, .rewrite, .summarize, .fixGrammar]
    /// Selections longer than this use the default model instead of Haiku.
    static let haikuCharacterLimit = 4_000

    var title: String {
        switch self {
        case .explain: return "Explain"
        case .rewrite: return "Rewrite"
        case .summarize: return "Summarize"
        case .fixGrammar: return "Fix Grammar"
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

    var phase: Phase = .choosing
    var preview = ""
    var result = ""
    var askText = ""
    var isAsking = false
    var status: String?
    var offerClipboard = false
    var hasKey = true

    @ObservationIgnored var selection: CapturedSelection?
    @ObservationIgnored private let client: AnthropicClient
    @ObservationIgnored private let context: AppContext
    @ObservationIgnored private let defaultModel: () -> ClaudeModel
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored var closePanel: () -> Void = {}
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
                phase = .unavailable("Avionics needs Accessibility permission to read the selected text.")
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
        phase = .streaming
        let model = action.model(selectionLength: selection.text.count, defaultModel: defaultModel())
        let engine = ChatEngine(client: client, toolBox: nil, system: Prompts.selectionSystem)
        engine.onEvent = { [weak self] event in
            if case .textDelta(let text) = event { self?.result += text }
        }
        task = Task { [weak self] in
            let outcome = await engine.send(userContent: action.userContent(selection: selection.text), model: model)
            guard let self, !Task.isCancelled else { return }
            switch outcome {
            case .completed: self.phase = .done
            case .cutOff: self.phase = .done; self.status = "The response was cut off."
            case .refused: self.result = ""; self.phase = .failed("Claude declined to respond to this text.")
            case .cancelled: self.phase = .done
            case .roundLimit: self.phase = .done
            case .failed(let error):
                if error == .missingKey { self.hasKey = false }
                self.phase = .failed(error.userMessage)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        if phase == .streaming { phase = .done }
    }

    func copy() {
        PasteboardWriter.write(result, guard: context.pasteboardGuard)
        status = "Copied."
    }

    func replace() {
        guard let selection, !result.isEmpty else { return }
        let text = result
        let context = self.context
        closePanel()
        Task {
            let outcome = await SelectionReader.replace(selection, with: text, context: context)
            if case .failed(let message) = outcome { context.log.info("Replace fell back: \(message)", category: "claude") }
        }
    }

    func cancelAll() {
        task?.cancel()
        task = nil
    }
}

struct SelectionView: View {
    @Bindable var model: SelectionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch model.phase {
            case .unavailable(let message):
                Text(message).fixedSize(horizontal: false, vertical: true)
                if model.offerClipboard {
                    Button("Use Clipboard Text Instead") { model.useClipboard() }
                }
            default:
                if !model.hasKey {
                    Text("Add an Anthropic API key in Settings to use Claude.").foregroundStyle(.secondary)
                }
                Text(model.preview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                actions
                if model.phase != .choosing { resultView }
            }
        }
        .padding(12)
        .frame(width: 420)
        .frame(minHeight: 120)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(SelectionAction.quickActions, id: \.title) { action in
                    Button(action.title) { model.run(action) }
                }
                Button("Ask…") { model.isAsking = true }
            }
            .disabled(!model.hasKey || model.phase == .streaming)
            if model.isAsking {
                HStack {
                    TextField("Ask about the selection", text: $model.askText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.run(.ask(model.askText)) }
                    Button("Ask") { model.run(.ask(model.askText)) }
                        .disabled(model.askText.trimmingCharacters(in: .whitespaces).isEmpty || model.phase == .streaming)
                }
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder private var resultView: some View {
        Divider()
        ScrollView {
            Text(model.result.isEmpty && model.phase == .streaming ? "…" : model.result)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 60, maxHeight: 260)
        if case .failed(let message) = model.phase {
            Text(message).foregroundStyle(.red).font(.callout)
        }
        HStack {
            if let status = model.status { Text(status).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            if model.phase == .streaming {
                Button("Stop") { model.stop() }
            } else {
                Button("Copy") { model.copy() }.disabled(model.result.isEmpty)
                Button("Replace") { model.replace() }.disabled(model.result.isEmpty)
            }
        }
        .controlSize(.small)
    }
}
