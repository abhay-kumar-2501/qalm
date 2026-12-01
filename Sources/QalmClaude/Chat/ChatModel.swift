import AppKit
import QalmCore
import Observation

/// State of the chat panel. Conversations live in memory only.
@Observable @MainActor final class ChatModel {
    struct Entry: Identifiable, Equatable {
        enum Role: Equatable { case user, assistant, tool, notice }
        let id = UUID()
        var role: Role
        var text: String
        var hasImage = false
        var isError = false
    }

    enum KeyState: Equatable { case unknown, present, missing, rejected }
    enum PendingAction: Equatable { case none, continueCutOff, retry }

    var entries: [Entry] = []
    var input = ""
    var model: ClaudeModel
    var includeScreenshot = false
    var screenRecordingGranted = false
    var isBusy = false
    var keyState: KeyState = .unknown
    var pending: PendingAction = .none
    var keyEntry = ""
    var keyError: String?
    /// "Use selected text" (spec 2.5): shown for 5 s after `claude.invoke` opened chat because it
    /// could not read a selection through Accessibility.
    private(set) var showsSelectionChip = false

    @ObservationIgnored private let engine: ChatEngine
    @ObservationIgnored private let context: AppContext
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var replyStartIndex = 0
    @ObservationIgnored private var runID = 0
    @ObservationIgnored private let scheduler: any OneShotScheduling
    @ObservationIgnored private var chipTimer: ObservationToken?
    /// Runs the explicit selection path (v1 `claude.selection`, copy fallback included).
    @ObservationIgnored var onUseSelection: () -> Void = {}
    /// Called after the key is saved here so the feature can refresh its cached state.
    @ObservationIgnored var onKeyChanged: () -> Void = {}

    static let selectionChipDuration: Double = 5

    init(engine: ChatEngine, context: AppContext, model: ClaudeModel,
         scheduler: any OneShotScheduling = RunLoopScheduler()) {
        self.engine = engine
        self.context = context
        self.model = model
        self.scheduler = scheduler
        engine.onEvent = { [weak self] event in self?.handle(event) }
    }

    /// Re-reads key presence and Screen Recording status (on every panel open).
    func refreshState() {
        let hasKey = context.secrets.exists(account: KeychainStore.anthropicAPIKeyAccount)
        if !hasKey { keyState = .missing } else if keyState != .rejected { keyState = .present }
        screenRecordingGranted = context.permissions.status(.screenRecording) == .granted
        if !screenRecordingGranted { includeScreenshot = false }
    }

    var canSend: Bool {
        !isBusy && keyState == .present && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        let withScreenshot = includeScreenshot && screenRecordingGranted
        input = ""
        includeScreenshot = false   // per message
        pending = .none
        isBusy = true
        entries.append(Entry(role: .user, text: text, hasImage: withScreenshot))
        replyStartIndex = entries.count
        let model = self.model
        runID += 1
        let id = runID
        task = Task { [weak self] in
            guard let self else { return }
            var content: [JSON] = []
            if withScreenshot {
                switch await ScreenshotCapture.captureImageBlock(permissions: self.context.permissions) {
                case .success(let block): content.append(block)
                case .failure(let failure):
                    self.entries.removeLast()
                    self.input = text
                    self.addNotice(failure.message + " The message was not sent.", isError: true)
                    if id == self.runID { self.isBusy = false }
                    return
                }
            }
            content.append(["type": "text", "text": .string(text)])
            let outcome = await self.engine.send(userContent: content, model: model)
            self.finish(outcome, runID: id)
        }
    }

    /// Sends a message on behalf of the command-bar fallback.
    func send(text: String) {
        input = text
        send()
    }

    func stop() {
        task?.cancel()
        task = nil
        runID += 1
        if isBusy {
            isBusy = false
            dropEmptyAssistant()
            addNotice("Stopped.")
        }
    }

    // MARK: Selection chip and quoting

    func offerSelectionChip() {
        showsSelectionChip = true
        chipTimer?.cancel()
        chipTimer = scheduler.schedule(after: Self.selectionChipDuration) { [weak self] in self?.hideSelectionChip() }
    }

    func hideSelectionChip() {
        chipTimer?.cancel()
        chipTimer = nil
        if showsSelectionChip { showsSelectionChip = false }
    }

    func useSelection() {
        hideSelectionChip()
        onUseSelection()
    }

    /// "Open in chat" from the selection popover: the selection becomes a quoted block at the
    /// start of the input, ready for a question under it. Nothing is sent.
    func insertQuotedSelection(_ text: String) {
        let quote = QuotedBlock.make(text)
        input = input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? quote : quote + input
    }

    func newChat() {
        hideSelectionChip()
        task?.cancel()
        task = nil
        runID += 1
        isBusy = false
        pending = .none
        engine.reset()
        entries = []
    }

    func continueResponse() {
        guard !isBusy, pending == .continueCutOff else { return }
        pending = .none
        isBusy = true
        replyStartIndex = entries.count
        let model = self.model
        runID += 1
        let id = runID
        task = Task { [weak self] in
            guard let self else { return }
            self.finish(await self.engine.continueAfterCutOff(model: model), runID: id)
        }
    }

    func retry() {
        guard !isBusy, pending == .retry else { return }
        pending = .none
        isBusy = true
        replyStartIndex = entries.count
        let model = self.model
        runID += 1
        let id = runID
        task = Task { [weak self] in
            guard let self else { return }
            self.finish(await self.engine.retry(model: model), runID: id)
        }
    }

    func saveKey() {
        let key = keyEntry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        do {
            try context.secrets.write(key, account: KeychainStore.anthropicAPIKeyAccount)
            keyEntry = ""
            keyError = nil
            keyState = .present
            onKeyChanged()
        } catch {
            keyError = "The key could not be saved to the Keychain."
        }
    }

    func openSettings() {
        context.navigator.openSettings(.claude)
    }

    // MARK: Private

    private func handle(_ event: EngineEvent) {
        switch event {
        case .requestStarted:
            if entries.last?.role != .assistant { entries.append(Entry(role: .assistant, text: "")) }
        case .textDelta(let text):
            if entries.last?.role == .assistant {
                entries[entries.count - 1].text += text
            } else {
                entries.append(Entry(role: .assistant, text: text))
            }
        case .toolStarted(let name):
            dropEmptyAssistant()
            entries.append(Entry(role: .tool, text: "Using \(name)…"))
        case .toolFinished(let name, let isError):
            if let index = entries.lastIndex(where: { $0.role == .tool }) {
                entries[index].text = isError ? "\(name): not completed" : "Used \(name)"
                entries[index].isError = isError
            }
        }
    }

    private func finish(_ outcome: EngineOutcome, runID id: Int) {
        guard id == runID else { return }   // stopped or superseded
        isBusy = false
        task = nil
        dropEmptyAssistant()
        switch outcome {
        case .completed:
            break
        case .cancelled:
            addNotice("Stopped.")
        case .cutOff:
            pending = .continueCutOff
            addNotice("The response was cut off.")
        case .refused:
            // The partial reply is discarded; nothing from that turn was run.
            if replyStartIndex < entries.count {
                entries.removeSubrange(replyStartIndex..<entries.count)
            }
            addNotice("Claude declined to answer this message. You can rephrase it and try again.")
        case .roundLimit:
            addNotice("Stopped after 12 tool steps for this message.")
        case .failed(let error):
            switch error {
            case .missingKey: keyState = .missing
            case .unauthorized: keyState = .rejected
            default:
                if error.isRetryable { pending = .retry }
                addNotice(error.userMessage, isError: true)
            }
        }
    }

    private func dropEmptyAssistant() {
        if let last = entries.last, last.role == .assistant, last.text.isEmpty { entries.removeLast() }
    }

    private func addNotice(_ text: String, isError: Bool = false) {
        entries.append(Entry(role: .notice, text: text, isError: isError))
    }
}
