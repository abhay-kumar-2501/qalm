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
        /// The tool call of a `.tool` entry.
        var tool: ToolCall?
        /// Markdown blocks of an assistant entry, kept in step with `text`.
        var blocks: [MarkdownBlock] = []
    }

    /// How a run ended, for the Island's background-reply activity.
    enum RunEnd: Equatable { case replied, stopped, failed }

    /// Title length cap (first user message, first line).
    static let titleLength = 48
    /// Delta coalescing window: at most 20 transcript updates per second while streaming.
    static let flushInterval: Double = 0.05

    enum KeyState: Equatable { case unknown, present, missing, rejected }
    enum PendingAction: Equatable { case none, continueCutOff, retry, startNewChat }

    static let tooLongMessage = "This chat is too long for Claude. Start a new chat to keep going; your message is still in the box."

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
    /// Token sums for this conversation, over every request (tool rounds included).
    private(set) var usage = Usage()
    /// Estimated cost of this conversation in US dollars (sum of per-request costs).
    private(set) var cost: Double = 0
    /// Cost of the latest reply (all requests since the last message was sent).
    private(set) var lastReplyCost: Double = 0
    /// The most recent request's usage and model.
    private(set) var lastRequest: (usage: Usage, model: ClaudeModel)?
    /// Whether any usage arrived yet (the cost pill stays hidden until then).
    var hasUsage: Bool { lastRequest != nil }

    /// First user message, first line (quoted lines skipped), at most 48 characters; empty before
    /// the first message.
    var title: String {
        guard let first = entries.first(where: { $0.role == .user }) else { return "" }
        let line = first.text.split(separator: "\n", omittingEmptySubsequences: true)
            .first { !$0.hasPrefix(">") }.map(String.init) ?? first.text
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > Self.titleLength ? String(trimmed.prefix(Self.titleLength - 1)) + "…" : trimmed
    }

    @ObservationIgnored private let engine: ChatEngine
    @ObservationIgnored private let context: AppContext
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var replyStartIndex = 0
    /// Transcript index of the latest user message, and whether the running run is a Retry of it.
    /// A refusal after Retry removes that message and everything after it.
    @ObservationIgnored private var userEntryIndex: Int?
    @ObservationIgnored private var isRetryRun = false
    @ObservationIgnored private var runID = 0
    /// The text of the message the current run sent (nil for Continue and Retry runs). When
    /// that run fails before Claude replied, the message goes back into the composer.
    @ObservationIgnored private var sentText: String?
    /// Whether that message carried a screenshot (restored with it).
    @ObservationIgnored private var sentWithScreenshot = false
    /// Retry sends the composer again: the failed message was rolled back into it.
    @ObservationIgnored private var retrySendsComposer = false
    @ObservationIgnored private let scheduler: any OneShotScheduling
    @ObservationIgnored private var chipTimer: ObservationToken?
    /// Runs the explicit selection path (v1 `claude.selection`, copy fallback included).
    @ObservationIgnored var onUseSelection: () -> Void = {}
    /// Called after the key is saved here so the feature can refresh its cached state.
    @ObservationIgnored var onKeyChanged: () -> Void = {}
    /// Called when a run ends (reply finished, stopped, or failed).
    @ObservationIgnored var onRunEnded: (RunEnd) -> Void = { _ in }
    /// Text deltas not yet in the transcript (E5).
    @ObservationIgnored private var deltaBuffer = ""
    @ObservationIgnored private var flushToken: ObservationToken?
    @ObservationIgnored private var stream = MarkdownStream()
    @ObservationIgnored private let now: () -> Date
    /// The one live sensor subscription telemetry cards may hold.
    @ObservationIgnored let telemetryLive: TelemetryLiveLink
    /// Number of transcript flushes so far (diagnostics and tests).
    @ObservationIgnored private(set) var flushCount = 0

    static let selectionChipDuration: Double = 5

    init(engine: ChatEngine, context: AppContext, model: ClaudeModel,
         scheduler: any OneShotScheduling = RunLoopScheduler(), now: @escaping () -> Date = Date.init) {
        self.engine = engine
        self.context = context
        self.model = model
        self.scheduler = scheduler
        self.now = now
        telemetryLive = TelemetryLiveLink(sensors: context.sensors, power: context.power)
        engine.onEvent = { [weak self] event in self?.handle(event) }
    }

    /// Re-reads key presence and Screen Recording status (on every panel open).
    func refreshState() {
        let hasKey = context.secrets.exists(account: KeychainStore.anthropicAPIKeyAccount)
        if !hasKey { keyState = .missing } else if keyState != .rejected { keyState = .present }
        refreshScreenRecording()
    }

    /// The stored key changed (saved here, in Settings, or removed): a rejected key is no longer
    /// the one stored, so the key screen re-checks instead of staying up.
    func keyDidChange(account: String? = KeychainStore.anthropicAPIKeyAccount) {
        guard account == KeychainStore.anthropicAPIKeyAccount else { return }   // another secret
        let hasKey = context.secrets.exists(account: KeychainStore.anthropicAPIKeyAccount)
        keyState = hasKey ? .present : .missing
        if hasKey { keyError = nil }
    }

    private func refreshScreenRecording() {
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
        sentText = text
        sentWithScreenshot = withScreenshot
        retrySendsComposer = false
        includeScreenshot = false   // per message
        pending = .none
        isBusy = true
        entries.append(Entry(role: .user, text: text, hasImage: withScreenshot))
        userEntryIndex = entries.count - 1
        isRetryRun = false
        replyStartIndex = entries.count
        lastReplyCost = 0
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
                    if id == self.runID {
                        self.isBusy = false
                        self.onRunEnded(.failed)
                    }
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
        flushDeltas()
        if isBusy {
            isBusy = false
            finishRunningTools()
            dropEmptyAssistant()
            addNotice("Stopped.")
            onRunEnded(.stopped)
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
        let wasBusy = isBusy
        isBusy = false
        pending = .none
        engine.reset()
        cancelFlush()
        deltaBuffer = ""
        stream = MarkdownStream()
        entries = []
        usage = Usage()
        cost = 0
        lastReplyCost = 0
        lastRequest = nil
        telemetryLive.setNewest(nil)
        if wasBusy { onRunEnded(.stopped) }
    }

    func continueResponse() {
        guard !isBusy, pending == .continueCutOff else { return }
        pending = .none
        sentText = nil
        isBusy = true
        replyStartIndex = entries.count
        lastReplyCost = 0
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
        if retrySendsComposer {
            // The failed message is back in the composer: sending it again is the retry.
            retrySendsComposer = false
            if input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let sentText { input = sentText }
            pending = .none
            send()
            return
        }
        pending = .none
        sentText = nil
        isBusy = true
        isRetryRun = true
        replyStartIndex = entries.count
        lastReplyCost = 0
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
            retrySendsComposer = false
            if pending == .retry { pending = .none }
            onKeyChanged()
        } catch {
            keyError = "The key could not be saved to the Keychain."
        }
    }

    func openSettings() {
        context.navigator.openSettings(.claude)
    }

    /// Settings › Autopilot, where the price table behind the cost estimate is edited.
    func openPriceTable() {
        context.navigator.openSettings(.autopilot)
    }

    func openTelemetry() {
        context.navigator.openTelemetryDashboard()
    }

    /// The price table the cost estimate uses (Settings › Autopilot).
    var priceTable: AutopilotPriceTable { context.settings.get(.autopilotPriceTable) }

    /// Writes text to the clipboard, marked as qalm's own write.
    func copy(_ text: String) {
        PasteboardWriter.write(text, guard: context.pasteboardGuard)
    }

    // MARK: Private

    /// Feeds the transcript from engine events. Deltas are coalesced (one flush per 50 ms through
    /// the injected scheduler); every other event flushes the buffered text first, so text and
    /// tool cards keep their order.
    func handle(_ event: EngineEvent) {
        if case .textDelta(let text) = event {
            deltaBuffer += text
            if flushToken == nil {
                flushToken = scheduler.schedule(after: Self.flushInterval) { [weak self] in
                    self?.flushToken = nil
                    self?.flushDeltas()
                }
            }
            return
        }
        flushDeltas()
        switch event {
        case .textDelta:
            break
        case .requestStarted:
            if entries.last?.role != .assistant { startAssistant(text: "") }
        case .toolStarted(let id, let name, let inputJSON):
            dropEmptyAssistant()
            let input = (try? JSON.parse(inputJSON))?.objectValue ?? [:]
            let call = ToolCall(id: id, name: name, input: input, state: .running, output: nil, startedAt: now())
            entries.append(Entry(role: .tool, text: name, tool: call))
        case .toolFinished(let id, _, let isError, let output):
            if let index = entries.lastIndex(where: { $0.tool?.id == id }), var call = entries[index].tool {
                call.state = ToolCall.finishedState(isError: isError, output: output)
                call.output = output
                call.duration = max(0, now().timeIntervalSince(call.startedAt))
                entries[index].tool = call
                entries[index].isError = call.state != .succeeded
                if call.name == ReadTelemetryTool.name, call.state == .succeeded { telemetryLive.setNewest(call.id) }
            }
        case .usage(let requestUsage, let requestModel):
            let price = context.settings.get(.autopilotPriceTable).cost(of: requestUsage, model: requestModel.rawValue)
            usage = usage.adding(requestUsage)
            cost += price
            lastReplyCost += price
            lastRequest = (requestUsage, requestModel)
        }
    }

    /// Moves buffered deltas into the transcript and re-parses only the reply's unsettled tail.
    func flushDeltas() {
        cancelFlush()
        guard !deltaBuffer.isEmpty else { return }
        let text = deltaBuffer
        deltaBuffer = ""
        flushCount += 1
        if entries.last?.role == .assistant {
            let index = entries.count - 1
            let full = entries[index].text + text
            stream.update(full)
            entries[index].text = full
            entries[index].blocks = stream.blocks
        } else {
            startAssistant(text: text)
        }
    }

    private func startAssistant(text: String) {
        stream = MarkdownStream()
        stream.update(text)
        entries.append(Entry(role: .assistant, text: text, blocks: stream.blocks))
    }

    private func cancelFlush() {
        flushToken?.cancel()
        flushToken = nil
    }

    /// Tool cards still running when a run ends become "not completed".
    private func finishRunningTools() {
        for index in entries.indices where entries[index].tool?.state == .running {
            entries[index].tool?.state = .failed
            entries[index].isError = true
        }
    }

    private func finish(_ outcome: EngineOutcome, runID id: Int) {
        guard id == runID else { return }   // stopped or superseded
        flushDeltas()
        isBusy = false
        task = nil
        finishRunningTools()
        dropEmptyAssistant()
        defer { onRunEnded(Self.runEnd(for: outcome)) }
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
            if isRetryRun, let start = userEntryIndex, start < entries.count, entries[start].role == .user {
                // After Retry the engine went back to before the message, so the message and the tool
                // rounds of the failed run leave the transcript too; the text returns to the composer.
                let text = entries[start].text
                entries.removeSubrange(start..<entries.count)
                if input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { input = text }
            } else if replyStartIndex < entries.count {
                entries.removeSubrange(replyStartIndex..<entries.count)
            }
            isRetryRun = false
            addNotice("Claude declined to answer this message. You can rephrase it and try again.")
        case .roundLimit:
            addNotice("Stopped after 12 tool steps for this message.")
        case .failed(let error):
            let restored = restoreUnansweredMessage()
            switch error {
            case .missingKey: keyState = .missing
            case .unauthorized: keyState = .rejected
            default:
                if Self.isTooLong(error) {
                    pending = .startNewChat
                    addNotice(Self.tooLongMessage, isError: true)
                } else {
                    if error.isRetryable {
                        pending = .retry
                        retrySendsComposer = restored
                    }
                    addNotice(Self.plainMessage(error), isError: true)
                }
            }
        }
    }

    /// When the run failed before Claude replied (no text, no tool ran) and the composer is
    /// empty, the message comes out of the transcript and the history and goes back into the
    /// composer (with its screenshot choice), so nothing typed is lost and sending it again does
    /// not send it twice. If the user already typed something new, the failed message stays in
    /// the transcript and Retry re-sends it. Returns whether it moved the message.
    private func restoreUnansweredMessage() -> Bool {
        guard let text = sentText, input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              replyStartIndex == entries.count, replyStartIndex > 0,
              entries[replyStartIndex - 1].role == .user, entries[replyStartIndex - 1].text == text else { return false }
        entries.remove(at: replyStartIndex - 1)
        replyStartIndex -= 1
        engine.rollBackLastMessage()
        input = text
        includeScreenshot = sentWithScreenshot && screenRecordingGranted
        return true
    }

    /// The API's "prompt is too long" (or a request body over the size limit): no retry helps.
    static func isTooLong(_ error: ClaudeError) -> Bool {
        guard case .api(let status, let type, let message) = error else { return false }
        if status == 413 || type == "request_too_large" { return true }
        let lower = message.lowercased()
        return lower.contains("prompt is too long") || lower.contains("too many tokens")
            || (lower.contains("context") && lower.contains("exceed"))
    }

    /// The error in plain words; a timeout says what happened instead of a URL error.
    static func plainMessage(_ error: ClaudeError) -> String {
        if case .network(let message) = error, message == AnthropicClient.timeoutMessage {
            return "Claude did not answer in time. Check your connection and try again."
        }
        return error.userMessage
    }

    static func runEnd(for outcome: EngineOutcome) -> RunEnd {
        switch outcome {
        case .completed, .cutOff, .roundLimit: return .replied
        case .cancelled: return .stopped
        case .refused, .failed: return .failed
        }
    }

    /// The whole conversation as Markdown ("Copy conversation as Markdown").
    var markdownTranscript: String {
        var parts: [String] = []
        if !title.isEmpty { parts.append("# \(title)") }
        for entry in entries {
            switch entry.role {
            case .user:
                parts.append("**You**\n\n" + entry.text)
            case .assistant:
                guard !entry.text.isEmpty else { continue }
                parts.append("**Claude**\n\n" + entry.text)
            case .tool:
                guard let call = entry.tool else { continue }
                let shown = ToolPresentation(call)
                parts.append("> \(shown.title)\(shown.summary.map { " · \($0)" } ?? "") · \(shown.stateWord)")
            case .notice:
                parts.append("_\(entry.text)_")
            }
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    func copyTranscript() {
        PasteboardWriter.write(markdownTranscript, guard: context.pasteboardGuard)
    }

    private func dropEmptyAssistant() {
        if let last = entries.last, last.role == .assistant, last.text.isEmpty { entries.removeLast() }
    }

    private func addNotice(_ text: String, isError: Bool = false) {
        entries.append(Entry(role: .notice, text: text, isError: isError))
    }
}
