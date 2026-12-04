import AppKit
import Foundation
import QalmCore
import SwiftUI
import Synchronization
import Testing
@testable import QalmClaude

// Tests for the chat panel redesign (design spec section 3): engine events, usage and cost,
// delta coalescing, tool cards, the live telemetry card, the selection popover and the Island.

// MARK: - Helpers

/// Suspends until `condition` holds. It wakes when an `@Observable` property the condition
/// reads changes (Observation tracking), with a 250 ms recheck for anything unobserved, instead of
/// polling the main actor every 5 ms; so a loaded test run spends its main-actor time on the
/// code under test. `limit` only bounds a wait for something that never comes: running out
/// records an issue at the caller instead of falling through to assertions on a half-done run.
/// Returns how many times it woke up (its budget test reads it).
@discardableResult
@MainActor func waitUntil(_ condition: @escaping @MainActor () -> Bool, limit: Duration = .seconds(120),
                          sourceLocation: SourceLocation = #_sourceLocation) async -> Int {
    let deadline = ContinuousClock.now.advanced(by: limit)
    var wakeups = 0
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("waitUntil gave up after \(limit)", sourceLocation: sourceLocation)
            return wakeups
        }
        let wake = WakeOnce()
        withObservationTracking { _ = condition() } onChange: { wake.fire() }
        let recheck = Task { try? await Task.sleep(for: WakeOnce.recheck); wake.fire() }
        await wake.wait()
        recheck.cancel()
        wakeups += 1
    }
    return wakeups
}

/// A one-shot gate: `wait()` returns once `fire()` was called, before or after. The observation
/// change and the recheck both fire it; the second call does nothing.
final class WakeOnce: Sendable {
    static let recheck: Duration = .milliseconds(250)
    private enum State { case idle, fired, waiting(CheckedContinuation<Void, Never>) }
    private let state = Mutex(State.idle)

    func fire() {
        let waiter: CheckedContinuation<Void, Never>? = state.withLock { state in
            switch state {
            case .idle: state = .fired; return nil
            case .fired: return nil
            case .waiting(let continuation): state = .fired; return continuation
            }
        }
        waiter?.resume()
    }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let firedAlready: Bool = state.withLock { state in
                if case .fired = state { return true }
                state = .waiting(continuation)
                return false
            }
            if firedAlready { continuation.resume() }
        }
    }
}

/// A power fake whose screen-lock flag notifies observers.
@MainActor final class TriggerPower: PowerStateProviding {
    var source: PowerSource = .ac
    var isLowPowerMode = false
    var isScreenAsleepOrLocked = false { didSet { observers.values.forEach { $0() } } }
    private var observers: [Int: @MainActor () -> Void] = [:]
    private var next = 0
    var observerCount: Int { observers.count }
    func observe(_ onChange: @escaping @MainActor () -> Void) -> ObservationToken {
        next += 1
        let key = next
        observers[key] = onChange
        return ObservationToken { [weak self] in MainActor.assumeIsolated { _ = self?.observers.removeValue(forKey: key) } }
    }
}

enum SnapshotFixture {
    static func metric(_ id: String, _ category: MetricCategory, _ value: SnapshotValue, unit: String = "",
                       state: MetricState = .normal, title: String? = nil) -> SnapshotDocument.Metric {
        SnapshotDocument.Metric(id: id, title: title ?? id, category: category.rawValue, value: value, unit: unit,
                                state: state.rawValue, quality: "measured", source: .init(class: "P", detail: "test"),
                                sampledAt: "2026-12-01T14:02:11.000Z")
    }

    /// Two warnings, a caution, normal metrics in every fallback category, and text values.
    static var document: SnapshotDocument {
        SnapshotDocument(takenAt: "2026-12-01T14:02:11Z",
                         host: .init(model: "MacBook Air", chip: "M4", os: "26.1"),
                         metrics: [
                            metric("battery.percent", .power, .number(82), unit: "%", title: "Battery"),
                            metric("battery.temp", .power, .number(41), unit: "°C", state: .caution, title: "Battery temperature"),
                            metric("thermal.soc", .thermal, .number(58), unit: "°C", title: "SoC"),
                            metric("thermal.fan", .thermal, .number(0), unit: "rpm", title: "Fan"),
                            metric("cpu.load", .compute, .number(12.5), unit: "%", title: "CPU load"),
                            metric("memory.pressure", .memory, .number(91), unit: "%", state: .warning, title: "Memory pressure"),
                            metric("memory.used", .memory, .number(14.2), unit: "GB", title: "Memory used"),
                            metric("storage.free", .storage, .number(3.1), unit: "GB", state: .warning, title: "Free space"),
                            metric("network.name", .connectivity, .text("ok"), title: "Status"),
                            metric("network.rssi", .connectivity, .number(-61), unit: "dBm", title: "Signal"),
                            metric("system.uptime", .system, .number(3600), unit: "s", title: "Uptime"),
                         ])
    }

    static var json: String { (try? SnapshotEncoder.json(document)) ?? "{}" }
}

// MARK: - Engine events (E1, E2)

@MainActor @Suite struct EngineEventTests {
    @Test func toolEventsCarryIdInputAndOutput() async {
        let env = TestEnvironment()
        let log = RunLog()
        let (client, _) = makeClient([streamResponse(Transcripts.oneTool()), streamResponse(Transcripts.plainText(["Done."]))])
        let engine = ChatEngine(client: client, toolBox: ToolBox(tools: [StubOpenApp(log: log)], context: env.context))
        var events: [EngineEvent] = []
        engine.onEvent = { events.append($0) }
        _ = await engine.send(userContent: [["type": "text", "text": "Open Safari"]], model: .opus)
        #expect(events.contains(.toolStarted(id: "toolu_1", name: "open_app", inputJSON: Data(#"{"name": "Safari"}"#.utf8))))
        #expect(events.contains(.toolFinished(id: "toolu_1", name: "open_app", isError: false, output: "Opened Safari.")))
        let usages = events.compactMap { e -> Usage? in if case .usage(let u, _) = e { return u }; return nil }
        #expect(usages.count == 2)                       // one per request, tool round included
        #expect(usages.first == Usage(inputTokens: 25, outputTokens: 12, cacheReadInputTokens: 10))
        // The usage of a tool round arrives before its tool runs.
        let usageIndex = events.firstIndex { if case .usage = $0 { return true }; return false }
        let toolIndex = events.firstIndex { if case .toolStarted = $0 { return true }; return false }
        #expect(usageIndex! < toolIndex!)
    }

    @Test func aDeclinedToolEndsDeclined() {
        #expect(ToolCall.finishedState(isError: true, output: ToolOutput.declined.text) == .declined)
        #expect(ToolCall.finishedState(isError: true, output: "Unknown tool") == .failed)
        #expect(ToolCall.finishedState(isError: false, output: "ok") == .succeeded)
    }
}

// MARK: - Usage, cost, title (E3, E4, E6)

@MainActor @Suite struct ChatUsageTests {
    private func model(_ env: TestEnvironment, responses: [MockURLProtocol.Response],
                       scheduler: ManualScheduler = ManualScheduler()) -> ChatModel {
        let (client, _) = makeClient(responses)
        let log = RunLog()
        let engine = ChatEngine(client: client, toolBox: ToolBox(tools: [StubOpenApp(log: log)], context: env.context))
        let model = ChatModel(engine: engine, context: env.context, model: .opus, scheduler: scheduler)
        model.refreshState()
        return model
    }

    @Test func usageIsSummedAcrossToolRounds() async throws {
        let env = TestEnvironment()
        let chat = model(env, responses: [streamResponse(Transcripts.oneTool()), streamResponse(Transcripts.plainText(["Done."]))])
        var ends: [ChatModel.RunEnd] = []
        chat.onRunEnded = { ends.append($0) }
        chat.send(text: "Open Safari")
        await waitUntil { !chat.isBusy }
        #expect(chat.usage == Usage(inputTokens: 50, outputTokens: 24, cacheReadInputTokens: 20))
        #expect(chat.lastRequest?.model == .opus)
        // Opus defaults: $4 in, $20 out, $0.20 cache read per MTok.
        let one: Double = (100.0 + 240.0 + 2.0) / 1_000_000
        #expect(abs(chat.cost - 2 * one) < 1e-12)
        #expect(abs(chat.lastReplyCost - 2 * one) < 1e-12)
        #expect(ends == [.replied])
        // Text before the tool, the tool card, the final text.
        #expect(chat.entries.map(\.role) == [.user, .assistant, .tool, .assistant])
        try #require(chat.entries.count == 4)   // a failed run fails here, it does not trap the process
        #expect(chat.entries[2].tool?.state == .succeeded)
        #expect(chat.entries[2].tool?.input == ["name": "Safari"])
        #expect(chat.entries[2].tool?.output == "Opened Safari.")
        #expect(chat.entries[3].blocks.map(\.kind) == [.paragraph])
    }

    @Test func costFollowsAnEditedPriceTable() {
        let env = TestEnvironment()
        let chat = model(env, responses: [])
        let usage = Usage(inputTokens: 1_000_000, outputTokens: 0)
        chat.handle(.usage(usage, model: .opus))
        #expect(abs(chat.cost - 4) < 1e-9)
        env.settings.set(.autopilotPriceTable, AutopilotPriceTable.defaults.upserting(
            AutopilotModelPrice(model: ClaudeModel.opus.rawValue, inputPerMTok: 10, outputPerMTok: 50)))
        chat.handle(.usage(usage, model: .opus))
        #expect(abs(chat.cost - 14) < 1e-9)
        #expect(ChatPanelText.modelSubtitle(.opus, table: chat.priceTable) == "claude-opus-5-5 · $10.00 / $50.00 per MTok")
        chat.newChat()
        #expect(chat.cost == 0)
        #expect(chat.usage == Usage())
        #expect(!chat.hasUsage)
    }

    @Test func titleIsTheFirstLineOfTheFirstMessage() {
        let env = TestEnvironment()
        let chat = model(env, responses: [])
        #expect(chat.title.isEmpty)
        chat.entries = [ChatModel.Entry(role: .user, text: "> quoted\n\nWhy is my Mac so warm today, and what is using all of the CPU?\nmore")]
        #expect(chat.title.count == 48)
        #expect(chat.title.hasPrefix("Why is my Mac so warm"))
        #expect(chat.title.hasSuffix("…"))
    }

    @Test func cacheShareAndCostFormat() {
        #expect(ChatPanelText.cost(0.0834) == "$0.083")
        let usage = Usage(inputTokens: 20, outputTokens: 5, cacheReadInputTokens: 68, cacheCreationInputTokens: 12)
        #expect(ChatPanelText.cacheShare(usage) == "68% of the prompt came from cache")
        #expect(ChatPanelText.cacheShare(Usage()) == "0% of the prompt came from cache")
        #expect(Usage(inputTokens: 1, outputTokens: 2).adding(Usage(inputTokens: 3, cacheReadInputTokens: 4))
                == Usage(inputTokens: 4, outputTokens: 2, cacheReadInputTokens: 4))
    }

    @Test func transcriptCopiesAsMarkdown() {
        let env = TestEnvironment()
        let chat = model(env, responses: [])
        chat.entries = [ChatModel.Entry(role: .user, text: "Open Safari")]
        chat.handle(.toolStarted(id: "t1", name: "open_app", inputJSON: Data(#"{"name":"Safari"}"#.utf8)))
        chat.handle(.toolFinished(id: "t1", name: "open_app", isError: false, output: "Opened Safari."))
        chat.handle(.textDelta("Done."))
        chat.flushDeltas()
        #expect(chat.markdownTranscript == "# Open Safari\n\n**You**\n\nOpen Safari\n\n> Open app · Safari · Succeeded\n\n**Claude**\n\nDone.\n")
    }
}

// MARK: - Chat error recovery

@MainActor @Suite struct ChatRecoveryTests {
    private func chat(_ responses: [MockURLProtocol.Response], secrets: (any SecretStoring)? = nil)
        -> (ChatModel, MockURLProtocol.Script) {
        let env = TestEnvironment(secrets: secrets)
        let (endpoint, script) = MockURLProtocol.register(responses)
        let session = AnthropicClient.makeSession(protocolClasses: [MockURLProtocol.self])
        let client = AnthropicClient(secrets: secrets ?? FakeSecrets(key: "sk-test-key"), session: session,
                                     endpoint: endpoint, sleeper: SleepRecorder().sleeper)
        let model = ChatModel(engine: ChatEngine(client: client, toolBox: nil), context: env.context, model: .opus,
                              scheduler: ManualScheduler())
        model.refreshState()
        return (model, script)
    }

    private func apiError(_ status: Int, _ type: String, _ message: String) -> MockURLProtocol.Response {
        MockURLProtocol.Response(status: status, body: Data(#"{"type":"error","error":{"type":"\#(type)","message":"\#(message)"}}"#.utf8))
    }

    @Test func aFailedMessageGoesBackIntoTheComposer() async {
        let (model, script) = chat([apiError(500, "api_error", "Internal server error"), streamResponse(Transcripts.plainText(["Hi"]))])
        model.input = "What is using the battery?"
        model.send()
        await waitUntil { !model.isBusy }
        #expect(model.input == "What is using the battery?")
        #expect(!model.entries.contains { $0.role == .user })
        #expect(model.pending == .retry)
        // Retry sends it once: the history does not hold a second copy.
        model.retry()
        await waitUntil { !model.isBusy && model.entries.contains { $0.role == .assistant } }
        #expect(model.input.isEmpty)
        #expect(model.entries.filter { $0.role == .user }.map(\.text) == ["What is using the battery?"])
        let last = script.bodyJSON.last?["messages"]?.arrayValue ?? []
        #expect(last.count == 1)
    }

    /// The failed run left a tool card in the transcript; a refusal after Retry takes the message
    /// and that card out, so the chat is not stuck showing a message Claude never received.
    @Test func aRefusalAfterRetryRemovesTheMessageAndItsToolRounds() async {
        let (model, _) = chat([streamResponse(Transcripts.oneTool()), apiError(500, "api_error", "boom"),
                               streamResponse(Transcripts.refusal())])
        model.input = "Open Safari"
        model.send()
        await waitUntil { !model.isBusy }
        #expect(model.pending == .retry)
        #expect(model.entries.contains { $0.role == .tool })
        model.retry()
        await waitUntil { !model.isBusy }
        #expect(!model.entries.contains { $0.role == .user })
        #expect(!model.entries.contains { $0.role == .tool })
        #expect(model.input == "Open Safari")
        #expect(model.pending == .none)
    }

    @Test func aFailureKeepsTheMessageWhenSomethingNewIsTyped() async {
        let (model, script) = chat([apiError(500, "api_error", "Internal server error"), streamResponse(Transcripts.plainText(["Hi"]))])
        model.input = "First question"
        model.send()
        model.input = "A second thought"                 // typed while the first was sending
        await waitUntil { !model.isBusy }
        #expect(model.input == "A second thought")       // not overwritten
        #expect(model.entries.first { $0.role == .user }?.text == "First question")
        #expect(model.pending == .retry)
        model.retry()                                    // re-sends the kept message
        await waitUntil { !model.isBusy && model.entries.contains { $0.role == .assistant } }
        #expect(model.input == "A second thought")
        let sent = script.bodyJSON.last?["messages"]?.arrayValue ?? []
        #expect(sent.count == 1)
    }

    @Test func aTooLongChatOffersANewChatAndKeepsTheMessage() async {
        let (model, _) = chat([apiError(400, "invalid_request_error", "prompt is too long: 210000 tokens > 200000 maximum")])
        model.input = "One more question"
        model.send()
        await waitUntil { !model.isBusy }
        #expect(model.pending == .startNewChat)
        #expect(model.entries.last?.text == ChatModel.tooLongMessage)
        #expect(!(model.entries.last?.text.contains("prompt is too long") ?? true))
        #expect(model.input == "One more question")
        model.newChat()
        #expect(model.entries.isEmpty)
        #expect(model.pending == .none)
        #expect(model.input == "One more question")
    }

    @Test func tooLongIsRecognised() {
        #expect(ChatModel.isTooLong(.api(status: 400, type: "invalid_request_error", message: "prompt is too long: 1 tokens > 0 maximum")))
        #expect(ChatModel.isTooLong(.api(status: 413, type: "request_too_large", message: "Request exceeds the maximum size")))
        #expect(!ChatModel.isTooLong(.api(status: 400, type: "invalid_request_error", message: "messages: field required")))
        #expect(!ChatModel.isTooLong(.network("x")))
    }

    @Test func aTimeoutSaysSoPlainlyAndOffersRetry() async {
        let (model, _) = chat([MockURLProtocol.Response(status: 0, body: Data(), failure: .timedOut)])
        model.input = "Hello"
        model.send()
        await waitUntil { !model.isBusy }
        #expect(model.pending == .retry)
        #expect(model.entries.last?.text == "Claude did not answer in time. Check your connection and try again.")
        #expect(model.input == "Hello")
    }

    @Test func requestsGiveUpAfterAMinuteOfSilence() {
        #expect(AnthropicClient.makeSession().configuration.timeoutIntervalForRequest == AnthropicClient.idleTimeout)
        #expect(AnthropicClient.idleTimeout <= 120)
    }

    @Test func aFixedKeyClearsTheRejectedScreen() async {
        let secrets = CountingSecrets(key: "sk-bad")
        let (model, _) = chat([MockURLProtocol.Response(status: 401,
                                                       body: Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8))],
                              secrets: secrets)
        model.input = "Hello"
        model.send()
        await waitUntil { !model.isBusy }
        #expect(model.keyState == .rejected)
        #expect(model.input == "Hello")
        model.refreshState()
        #expect(model.keyState == .rejected)          // reopening alone does not hide the problem
        secrets.key.withLock { $0 = "sk-good" }
        model.keyDidChange(account: "some.other.secret")
        #expect(model.keyState == .rejected)          // another secret changed: not ours
        model.keyDidChange()                          // the Keychain reported a change
        #expect(model.keyState == .present)
        #expect(model.canSend)
        secrets.key.withLock { $0 = nil }
        model.keyDidChange()
        #expect(model.keyState == .missing)
    }

    @Test func shiftReturnInsertsTheNewlineAtTheCaret() {
        let text = "Hello world"
        let caret = text.index(text.startIndex, offsetBy: 5)
        let edit = ComposerEditing.insertingNewline(into: text, at: TextSelection(insertionPoint: caret))
        #expect(edit.text == "Hello\n world")
        if case .selection(let range) = edit.selection.indices {
            #expect(edit.text.distance(from: edit.text.startIndex, to: range.lowerBound) == 6)
        } else {
            Issue.record("expected a caret")
        }
        let selected = TextSelection(range: text.index(text.startIndex, offsetBy: 5)..<text.endIndex)
        #expect(ComposerEditing.insertingNewline(into: text, at: selected).text == "Hello\n")
        #expect(ComposerEditing.insertingNewline(into: text, at: nil).text == "Hello world\n")
    }
}

// MARK: - Delta coalescing (E5)

@MainActor @Suite struct CoalescingTests {
    private func model(_ scheduler: ManualScheduler, now: @escaping () -> Date = Date.init) -> ChatModel {
        let env = TestEnvironment()
        let (client, _) = makeClient([])
        return ChatModel(engine: ChatEngine(client: client, toolBox: nil), context: env.context, model: .opus,
                         scheduler: scheduler, now: now)
    }

    @Test func manyDeltasMakeOneFlush() {
        let scheduler = ManualScheduler()
        let chat = model(scheduler)
        chat.handle(.requestStarted)
        for word in ["Hello", ", ", "world", ". ", "More", " text"] { chat.handle(.textDelta(word)) }
        #expect(chat.entries.last?.text == "")          // nothing shown before the flush
        #expect(scheduler.pendingCount == 1)            // one flush scheduled, not six
        scheduler.advance(by: 0.049)
        #expect(chat.flushCount == 0)
        scheduler.advance(by: 0.002)
        #expect(chat.flushCount == 1)
        #expect(chat.entries.last?.text == "Hello, world. More text")
        #expect(chat.entries.last?.blocks.count == 1)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func aToolEventFlushesFirst() throws {
        let scheduler = ManualScheduler()
        var clock = Date(timeIntervalSince1970: 1_000)
        let chat = model(scheduler, now: { clock })
        chat.handle(.requestStarted)
        chat.handle(.textDelta("Checking "))
        chat.handle(.textDelta("the sensors."))
        chat.handle(.toolStarted(id: "t1", name: "read_telemetry", inputJSON: Data("{}".utf8)))
        #expect(scheduler.pendingCount == 0)
        #expect(chat.entries.map(\.role) == [.assistant, .tool])
        try #require(chat.entries.count == 2)
        #expect(chat.entries[0].text == "Checking the sensors.")
        #expect(chat.entries[1].tool?.state == .running)
        clock = clock.addingTimeInterval(0.4)
        chat.handle(.toolFinished(id: "t1", name: "read_telemetry", isError: true, output: ToolOutput.declined.text))
        #expect(chat.entries[1].tool?.state == .declined)
        #expect(abs((chat.entries[1].tool?.duration ?? 0) - 0.4) < 0.001)
        #expect(chat.flushCount == 1)
    }

    @Test func usageAndRequestEventsFlushToo() {
        let scheduler = ManualScheduler()
        let chat = model(scheduler)
        chat.handle(.textDelta("Partial"))
        chat.handle(.usage(Usage(inputTokens: 1), model: .haiku))
        #expect(chat.entries.last?.text == "Partial")
        #expect(scheduler.pendingCount == 0)
    }

    @Test func theIncrementalParseMatchesAFullParse() {
        let text = "# Title\n\nSome *text* here.\n\n```swift\nlet a = 1\n\nlet b = 2\n```\n\n- one\n- [x] two\n\n| a | b |\n|:--|--:|\n| 1 | 2 |\n\nEnd."
        var stream = MarkdownStream()
        var prefix = ""
        for character in text {
            prefix.append(character)
            stream.update(prefix)
            #expect(stream.blocks == MarkdownBlocks.parse(prefix), "prefix: \(prefix.debugDescription)")
        }
    }
}

// MARK: - Tool cards (3.4)

@Suite struct ToolPresentationTests {
    private func call(_ name: String, _ input: [String: JSON] = [:], state: ToolCall.State = .succeeded,
                      duration: TimeInterval? = 0.4) -> ToolCall {
        ToolCall(id: "t", name: name, input: input, state: state, output: nil, startedAt: Date(), duration: duration)
    }

    @Test func everyStandardToolHasASymbolTitleAndSummary() {
        let cases: [(ToolCall, String, String, String?)] = [
            (call("open_app", ["name": "Safari"]), "app.badge", "Open app", "Safari"),
            (call("open_file", ["path": "/Users/me/Documents/Report.pdf"]), "doc", "Open file", "Report.pdf"),
            (call("search_files", ["query": "invoice"]), "magnifyingglass", "Search files", "“invoice”"),
            (call("read_clipboard"), "clipboard", "Read clipboard", nil),
            (call("write_clipboard", ["text": "hello"]), "clipboard.fill", "Write clipboard", "5 characters"),
            (call("run_shortcut", ["name": "Morning"]), "square.stack.3d.up", "Run shortcut", "Morning"),
            (call("create_note", ["title": "Groceries", "body": "milk"]), "note.text.badge.plus", "Create note", "Groceries"),
            (call("read_telemetry"), "waveform.path.ecg", "Read telemetry", "All categories"),
            (call("read_telemetry", ["categories": "thermal, power"]), "waveform.path.ecg", "Read telemetry", "Battery & Power, Thermal"),
            (call("mystery_tool"), "wrench.and.screwdriver", "mystery_tool", nil),
        ]
        for (call, symbol, title, summary) in cases {
            let shown = ToolPresentation(call)
            #expect(shown.symbol == symbol)
            #expect(shown.title == title)
            #expect(shown.summary == summary)
        }
        // Every standard tool is covered by the table (none falls through to the raw name).
        for tool in ToolBox.standardTools {
            #expect(ToolPresentation(call(type(of: tool).name)).symbol != "wrench.and.screwdriver")
        }
    }

    @Test func statesAndAccessibility() {
        #expect(ToolPresentation(call("read_telemetry")).accessibilityLabel(expanded: false)
                == "Read telemetry, All categories, succeeded, 0.4 seconds. Collapsed.")
        #expect(ToolPresentation(call("open_app", state: .declined)).stateWord == "Declined")
        #expect(ToolPresentation(call("open_app", state: .failed)).stateWord == "Not completed")
        #expect(ToolPresentation(call("open_app", state: .running, duration: nil)).accessibilityLabel(expanded: true)
                == "Open app, running. Expanded.")
        #expect(ToolPresentation.durationText(0.42) == "0.4 s")
        #expect(ToolPresentation.durationText(12.6) == "13 s")
        #expect(ToolPresentation.prettyInput(["b": 1, "a": "x"]) == "{\n  \"a\" : \"x\",\n  \"b\" : 1\n}")
        #expect(ToolPresentation.prettyInput([:]) == "{}")
    }
}

// MARK: - Live telemetry card (3.4)

@MainActor @Suite struct TelemetryCardTests {
    @Test func tilePriorityFromAFixtureSnapshot() throws {
        let content = try #require(TelemetryCardContent(resultText: SnapshotFixture.json))
        // Non-normal first, worst first (warnings by category order, then the caution), then the
        // first numeric metric of power, thermal, compute ... until six.
        #expect(content.tiles.map(\.id) == ["memory.pressure", "storage.free", "battery.temp",
                                            "battery.percent", "thermal.soc", "cpu.load"])
        #expect(content.metricCount == 11)
        #expect(!content.isTruncated)
        #expect(content.caption(timeZone: TimeZone(identifier: "UTC")!) == "Snapshot · 14:02:11 · 11 metrics · MacBook Air, M4")
        #expect(content.groups.map(\.title).first == "Battery & Power")
    }

    @Test func oneNonNormalMetricPerCategory() {
        var document = SnapshotFixture.document
        document.metrics.append(SnapshotFixture.metric("memory.swap", .memory, .number(9), unit: "GB", state: .caution))
        let tiles = TelemetryCardContent.tiles(from: document).map(\.id)
        #expect(tiles.filter { $0.hasPrefix("memory.") } == ["memory.pressure"])
    }

    @Test func truncatedAndEmptySnapshots() throws {
        var document = SnapshotFixture.document
        document.truncated = true
        let truncated = TelemetryCardContent(document: document)
        #expect(truncated.isTruncated)
        let empty = try #require(TelemetryCardContent(resultText: try SnapshotEncoder.json(SnapshotDocument(
            takenAt: "2026-12-01T14:02:11Z", host: .init(), metrics: [], note: "No readings were available for those categories."))))
        #expect(empty.tiles.isEmpty)
        #expect(empty.caption(timeZone: TimeZone(identifier: "UTC")!) == "Snapshot · 14:02:11 · 0 metrics")
        #expect(TelemetryCardContent(resultText: "Sensors are switched off") == nil)
        #expect(TelemetryCardContent(resultText: #"{"schema":"other/1"}"#) == nil)
    }

    @Test func valueAndLiveText() {
        let metric = SnapshotFixture.metric("thermal.soc", .thermal, .number(61), unit: "°C")
        #expect(TelemetryCardContent.valueText(metric) == "61 °C")
        #expect(TelemetryCardContent.valueText(SnapshotFixture.metric("b", .power, .number(82), unit: "%")) == "82%")
        #expect(TelemetryCardContent.liveText(now: 58, snapshot: 61, unit: "°C") == "now 58 °C ▼ 3")
        #expect(TelemetryCardContent.liveText(now: 63.5, snapshot: 61, unit: "°C") == "now 63.5 °C ▲ 2.5")
        #expect(TelemetryCardContent.liveText(now: 61, snapshot: 61, unit: "°C") == "now 61 °C")
    }

    @Test func subscriptionHeldOnlyByTheNewestVisibleCard() {
        let hub = FakeSensorHub()
        let power = TriggerPower()
        let link = TelemetryLiveLink(sensors: hub, power: power)
        let ids = ["thermal.soc", "battery.percent"]
        link.setNewest("old")
        link.cardAppeared("old", metricIDs: ids)
        #expect(hub.activeSubscriptions.isEmpty)        // panel not visible yet
        link.setPanelVisible(true)
        #expect(hub.activeSubscriptions.map(\.ids) == [Set(ids.map { MetricID($0) })])
        #expect(hub.activeSubscriptions.map(\.demand) == [.live])
        #expect(link.activeCardID == "old")

        hub.publish("thermal.soc", .number(57))
        #expect(link.values["thermal.soc"] == 57)

        // A newer card that is not on screen: the old one lets go, nobody subscribes.
        link.setNewest("new")
        #expect(hub.activeSubscriptions.isEmpty)
        #expect(link.activeCardID == nil)
        #expect(link.values.isEmpty)
        link.cardAppeared("new", metricIDs: ["cpu.load"])
        #expect(hub.activeSubscriptions.map(\.ids) == [["cpu.load"]])
        #expect(link.activeCardID == "new")

        // Scrolled away.
        link.cardDisappeared("new")
        #expect(hub.activeSubscriptions.isEmpty)
        link.cardAppeared("new", metricIDs: ["cpu.load"])
        #expect(hub.activeSubscriptions.count == 1)

        // Screen lock.
        power.isScreenAsleepOrLocked = true
        #expect(hub.activeSubscriptions.isEmpty)
        power.isScreenAsleepOrLocked = false
        #expect(hub.activeSubscriptions.count == 1)

        // Panel closes: subscription and power observer both go.
        link.setPanelVisible(false)
        #expect(hub.activeSubscriptions.isEmpty)
        #expect(power.observerCount == 0)
    }

    @Test func theChatModelMarksTheNewestTelemetryCard() {
        let env = TestEnvironment()
        let hub = FakeSensorHub()
        env.context.sensors = hub
        let (client, _) = makeClient([])
        let chat = ChatModel(engine: ChatEngine(client: client, toolBox: nil), context: env.context, model: .opus,
                             scheduler: ManualScheduler())
        chat.handle(.toolStarted(id: "a", name: "read_telemetry", inputJSON: Data("{}".utf8)))
        chat.handle(.toolFinished(id: "a", name: "read_telemetry", isError: false, output: SnapshotFixture.json))
        #expect(chat.telemetryLive.isNewest("a"))
        chat.handle(.toolStarted(id: "b", name: "read_telemetry", inputJSON: Data("{}".utf8)))
        chat.handle(.toolFinished(id: "b", name: "read_telemetry", isError: false, output: SnapshotFixture.json))
        #expect(chat.telemetryLive.isNewest("b"))
        #expect(!chat.telemetryLive.isNewest("a"))
        chat.newChat()
        #expect(!chat.telemetryLive.isNewest("b"))
    }
}

// MARK: - Selection popover (3.6, E7)

@MainActor @Suite struct SelectionPopoverTests {
    @Test func numberKeysMapToTheQuickActions() {
        #expect(SelectionAction.quickAction(forKey: "1") == .explain)
        #expect(SelectionAction.quickAction(forKey: "2") == .rewrite)
        #expect(SelectionAction.quickAction(forKey: "3") == .summarize)
        #expect(SelectionAction.quickAction(forKey: "4") == .fixGrammar)
        #expect(SelectionAction.quickAction(forKey: "5") == nil)
        #expect(SelectionAction.quickAction(forKey: "0") == nil)
        #expect(SelectionAction.quickAction(forKey: "a") == nil)
        #expect(SelectionAction.quickActions.compactMap(\.keyEquivalent) == ["1", "2", "3", "4"])
        #expect(SelectionAction.ask("x").keyEquivalent == nil)
    }

    @Test func theChangeViewIsOnlyForRewriteAndFixGrammar() {
        #expect(SelectionAction.rewrite.offersChangeView)
        #expect(SelectionAction.fixGrammar.offersChangeView)
        #expect(!SelectionAction.explain.offersChangeView)
        #expect(!SelectionAction.summarize.offersChangeView)
        #expect(!SelectionAction.ask("why").offersChangeView)
    }

    private func run(_ action: SelectionAction) async -> SelectionModel {
        let env = TestEnvironment()
        let (client, _) = makeClient([streamResponse(Transcripts.plainText(["Their going ", "home."]))])
        let model = SelectionModel(client: client, context: env.context, defaultModel: { .opus })
        model.load(.success(CapturedSelection(text: "They're going home.", source: .clipboard, element: nil, targetApp: nil)),
                   hasKey: true)
        model.run(action)
        await waitUntil { model.phase == .done }
        return model
    }

    @Test func aFinishedRewriteOffersChangesAndCost() async {
        let model = await run(.fixGrammar)
        #expect(model.offersChangeView)
        #expect(model.modelUsed == .haiku)
        #expect(model.usage == Usage(inputTokens: 25, outputTokens: 12, cacheReadInputTokens: 10))
        let expected: Double = (2.5 + 6.0 + 0.1) / 1_000_000
        #expect(abs(model.cost - expected) < 1e-12)
        #expect(model.costCaption == "Haiku · < $0.0001")
        let explained = await run(.explain)
        #expect(!explained.offersChangeView)
    }

    private func runWith(_ events: [String], _ action: SelectionAction = .fixGrammar) async -> SelectionModel {
        let env = TestEnvironment()
        let (client, _) = makeClient([streamResponse(events)])
        let model = SelectionModel(client: client, context: env.context, defaultModel: { .opus })
        model.load(.success(CapturedSelection(text: "They're going home.", source: .clipboard, element: nil, targetApp: nil)),
                   hasKey: true)
        model.run(action)
        await waitUntil { model.phase != .streaming }
        return model
    }

    @Test func onlyAFinishedReplyOffersReplace() async {
        let finished = await run(.fixGrammar)
        #expect(finished.canReplace)
        let cutOff = await runWith([Transcripts.messageStart()] + Transcripts.textBlock(0, ["Half a sent"])
                                   + [Transcripts.messageDelta("max_tokens"), Transcripts.messageStop])
        #expect(cutOff.phase == .done)
        #expect(!cutOff.result.isEmpty)
        #expect(!cutOff.canReplace)
        #expect(cutOff.status?.contains("Replace is off") == true)
    }

    @Test func aStoppedRewriteDoesNotOfferReplace() async {
        let env = TestEnvironment()
        let (client, _) = makeClient([streamResponse(Transcripts.plainText(["Their going ", "home."]))])
        let model = SelectionModel(client: client, context: env.context, defaultModel: { .opus })
        model.load(.success(CapturedSelection(text: "They're going home.", source: .clipboard, element: nil, targetApp: nil)),
                   hasKey: true)
        model.run(.rewrite)
        model.handle(.textDelta("Their go"))   // part of a reply has arrived
        model.stop()
        #expect(model.phase == .done)
        #expect(!model.result.isEmpty)
        #expect(!model.canReplace)
        #expect(model.status == SelectionModel.stoppedStatus)
        var closed = false
        model.closePanel = { closed = true }
        model.replace()                        // a stray click does nothing
        #expect(!closed)
    }

    @Test func captionAndHeights() {
        #expect(SelectionPanelText.caption(characters: 1284, appName: "Safari") == "1,284 characters · Safari")
        #expect(SelectionPanelText.caption(characters: 1, appName: nil) == "1 character")
        #expect(SelectionPanelText.height(for: .choosing, fitting: 150) == 196)
        #expect(SelectionPanelText.height(for: .choosing, fitting: 230) == 230)
        #expect(SelectionPanelText.height(for: .streaming, fitting: 100) == 460)
        #expect(SelectionPanelText.height(for: .failed("x"), fitting: 900) == 460)
    }

    @Test func changesAreStyledBeyondColour() throws {
        let ops = try #require(WordDiff.diff("Their going home", "They're going home"))
        let text = SelectionPanelText.changes(ops)
        let runs = Array(text.runs)
        #expect(runs.contains { $0.strikethroughStyle == .single })
        #expect(runs.contains { $0.underlineStyle == .single })
        #expect(String(text.characters) == "Their They're going home")
    }
}

// MARK: - Island (3.8)

@MainActor @Suite struct ClaudeIslandTests {
    /// An Island-like listener is attached: without one the bus keeps no transients.
    private func make() -> (ClaudeIslandActivity, ActivityCenter, ObservationToken) {
        let center = ActivityCenter(scheduler: ManualScheduler())
        let token = center.observe { _ in }
        return (ClaudeIslandActivity(activities: center, open: {}, stop: {}), center, token)
    }

    @Test func theSurfaceFollowsThePanel() {
        let (island, center, token) = make()
        defer { token.cancel() }
        island.panelShown()
        #expect(center.visibleSurfaces.contains(.claude))
        island.panelClosed(isBusy: false)
        #expect(!center.visibleSurfaces.contains(.claude))
        #expect(center.current.isEmpty)                 // closed while idle: nothing posted
    }

    @Test func closingMidRunPostsReplyingThenReplyReady() throws {
        let (island, center, token) = make()
        defer { token.cancel() }
        island.panelShown()
        island.panelClosed(isBusy: true)
        let replying = try #require(center.current.first { $0.id == "claude.reply" })
        #expect(replying.lifetime == .ongoing)
        #expect(replying.kind == .claude)
        #expect(replying.title == "Claude is replying")
        #expect(replying.actions.map(\.title) == ["Open", "Stop"])
        island.runEnded(.replied)
        let ready = try #require(center.current.first { $0.id == "claude.reply" })
        #expect(ready.lifetime == .transient(seconds: 6))
        #expect(ready.title == "Reply ready")
        #expect(ready.actions.map(\.title) == ["Open"])
    }

    @Test func stopEndsIt() {
        let (island, center, token) = make()
        defer { token.cancel() }
        island.panelClosed(isBusy: true)
        island.runEnded(.stopped)
        #expect(center.current.isEmpty)
    }

    @Test func aFailedBackgroundRunPostsReplyFailedWithOpen() throws {
        let (island, center, token) = make()
        defer { token.cancel() }
        island.panelClosed(isBusy: true)
        island.runEnded(.failed)
        let failed = try #require(center.current.first { $0.id == "claude.reply" })
        #expect(failed.title == "Reply failed")
        #expect(failed.lifetime == .transient(seconds: 6))
        #expect(failed.actions.map(\.title) == ["Open"])
        // With the panel open the chat shows the error; nothing is posted.
        let (open, openCenter, openToken) = make()
        defer { openToken.cancel() }
        open.panelShown()
        open.runEnded(.failed)
        #expect(openCenter.current.isEmpty)
    }

    @Test func runsThatEndWithThePanelOpenPostNothing() {
        let (island, center, token) = make()
        defer { token.cancel() }
        island.panelShown()
        island.runEnded(.replied)
        #expect(center.current.isEmpty)
        // Reopening the panel during a background run takes the activity away.
        island.panelClosed(isBusy: true)
        island.panelShown()
        #expect(center.current.isEmpty)
        island.runEnded(.replied)
        #expect(center.current.isEmpty)
    }

    @Test func runEndMapping() {
        #expect(ChatModel.runEnd(for: .completed) == .replied)
        #expect(ChatModel.runEnd(for: .cutOff) == .replied)
        #expect(ChatModel.runEnd(for: .cancelled) == .stopped)
        #expect(ChatModel.runEnd(for: .failed(.network("x"))) == .failed)
        #expect(ChatModel.runEnd(for: .refused) == .failed)
    }
}

// MARK: - Smoke renders

@MainActor @Suite struct ChatPanelSmokeTests {
    static func chat(key: String? = "sk-test-key") -> (ChatModel, TestEnvironment) {
        let env = TestEnvironment(key: key)
        let (client, _) = makeClient([])
        let model = ChatModel(engine: ChatEngine(client: client, toolBox: nil), context: env.context, model: .opus,
                              scheduler: ManualScheduler())
        model.refreshState()
        return (model, env)
    }

    private func render(_ model: ChatModel) -> NSHostingView<ChatView> {
        let host = NSHostingView(rootView: ChatView(model: model, close: {}))
        host.frame = NSRect(origin: .zero, size: ClaudeFeature.chatSize)
        host.layoutSubtreeIfNeeded()
        return host
    }

    @Test func everyStateLaysOut() {
        let (empty, _) = Self.chat()
        #expect(render(empty).fittingSize.width >= 400)

        let (streaming, _) = Self.chat()
        streaming.entries = [ChatModel.Entry(role: .user, text: "Why is it warm?")]
        streaming.isBusy = true
        streaming.handle(.requestStarted)
        streaming.handle(.textDelta("## Thermal\n\nThe SoC is at **58 °C**.\n\n```swift\nlet x = 1\n"))
        streaming.flushDeltas()
        _ = render(streaming)

        let (cutOff, _) = Self.chat()
        cutOff.entries = [ChatModel.Entry(role: .user, text: "Write a long story")]
        cutOff.pending = .continueCutOff
        _ = render(cutOff)
        #expect(ChatPanelText.pendingMessage(cutOff) == "The reply was cut off.")

        let (retry, _) = Self.chat()
        retry.entries = [ChatModel.Entry(role: .user, text: "Hi"),
                         ChatModel.Entry(role: .notice, text: "Claude is overloaded right now. Try again shortly.", isError: true)]
        retry.pending = .retry
        _ = render(retry)
        #expect(ChatPanelText.pendingMessage(retry) == "Claude is overloaded right now. Try again shortly.")

        let (missing, _) = Self.chat(key: nil)
        #expect(missing.keyState == .missing)
        _ = render(missing)
        #expect(ChatPanelText.keyTitle(.missing) == "Add an API key")

        let (rejected, _) = Self.chat()
        rejected.keyState = .rejected
        _ = render(rejected)
        #expect(ChatPanelText.keyTitle(.rejected) == "The API key was rejected")
    }

    @Test func panelTextHelpers() {
        #expect(ChatPanelText.hints == "↩ Send · ⇧↩ New line · ⌘N New chat · Esc Close")
        #expect(ChatPanelText.suggestions.count == 4)
        #expect(ChatPanelText.isNearBottom(contentHeight: 1000, offset: 570, visibleHeight: 400))
        #expect(!ChatPanelText.isNearBottom(contentHeight: 1000, offset: 500, visibleHeight: 400))
        let split = ChatPanelText.splitQuote("> one\n> two\n\nWhat does this mean?")
        #expect(split.quote == "one\ntwo")
        #expect(split.body == "What does this mean?")
        #expect(ChatPanelText.splitQuote("plain").quote == nil)
        #expect(CodeBlockView.languageTitle(nil) == "Text")
        #expect(CodeBlockView.languageTitle("swift") == "Swift")
        #expect(ClaudeFeature.chatSize == NSSize(width: 480, height: 640))
        #expect(ClaudeFeature.chatMinSize == NSSize(width: 400, height: 420))
    }
}
