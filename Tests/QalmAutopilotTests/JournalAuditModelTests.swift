import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmAutopilot

@Suite struct UndoJournalTests {
    @Test func undoRestoresMovesRenamesAndTrashesCreations() async throws {
        let dir = TempDir()
        let fm = FileManager.default
        let a = dir.file("Desktop/a.png", "A")
        let b = dir.file("Desktop/b.png", "B")
        let folder = dir.folder("Desktop/Screenshots/2026-11")
        let journal = UndoJournal(fileURL: dir.url.appendingPathComponent("task/journal.jsonl"))
        journal.record(.created(folder))
        let movedA = folder.appendingPathComponent("a.png")
        try fm.moveItem(at: a, to: movedA)
        journal.record(.moved(from: a, to: movedA))
        let renamedB = dir.url.appendingPathComponent("Desktop/b renamed.png")
        try fm.moveItem(at: b, to: renamedB)
        journal.record(.renamed(from: b, to: renamedB))

        // The journal is on disk as each entry is recorded (a quit mid-batch keeps it consistent).
        #expect(UndoJournal(fileURL: dir.url.appendingPathComponent("task/journal.jsonl")).entries.count == 3)

        let results = await journal.undoAll(using: FileUndoPerformer(trash: fakeTrash(dir)))
        #expect(results.allSatisfy { if case .undone = $0 { true } else { false } })
        #expect(try String(contentsOf: a, encoding: .utf8) == "A")
        #expect(try String(contentsOf: b, encoding: .utf8) == "B")
        #expect(!fm.fileExists(atPath: folder.path))
        #expect(!fm.fileExists(atPath: dir.url.appendingPathComponent("Desktop/Screenshots/2026-11").path))
        #expect(journal.isEmpty)
    }

    @Test func undoNeverOverwrites() async throws {
        let dir = TempDir()
        let original = dir.file("Desktop/report.pdf", "old")
        let moved = dir.folder("Desktop/Archive").appendingPathComponent("report.pdf")
        try FileManager.default.moveItem(at: original, to: moved)
        let journal = UndoJournal(fileURL: nil)
        journal.record(.moved(from: original, to: moved))
        dir.file("Desktop/report.pdf", "new one the user made")
        let results = await journal.undoAll(using: FileUndoPerformer(trash: fakeTrash(dir)))
        #expect(results.first?.text.contains("report 2.pdf") == true)
        #expect(try String(contentsOf: original, encoding: .utf8) == "new one the user made")
        #expect(try String(contentsOf: dir.url.appendingPathComponent("Desktop/report 2.pdf"), encoding: .utf8) == "old")
    }

    @Test func entriesThatCannotBeUndoneStay() async {
        let journal = UndoJournal(fileURL: nil)
        journal.record(.createdNote(identifier: "x"))
        journal.record(.moved(from: URL(fileURLWithPath: "/nonexistent/a"), to: URL(fileURLWithPath: "/nonexistent/b")))
        let results = await journal.undoAll(using: FileUndoPerformer())
        #expect(results.count == 2)
        #expect(journal.entries.count == 2)
    }
}

@Suite struct AuditLogTests {
    @Test func recordsAreJSONLinesAndRedacted() {
        let dir = TempDir()
        let store = AuditStore(root: dir.url, remove: fakeTrash(dir))
        let id = TaskID()
        let log = store.log(for: id)
        log.write("instruction", ["instruction": "Draft a reply"])
        log.write("tool_result", ["content": "Your verification code is 482913"])
        let records = log.records()
        #expect(records.map { $0["type"]?.stringValue } == ["instruction", "tool_result"])
        #expect(records[1]["content"]?.stringValue?.contains("[code hidden]") == true)
        let raw = (try? String(contentsOf: log.fileURL, encoding: .utf8)) ?? ""
        #expect(!raw.contains("482913"))
    }

    @Test func unfinishedTasksAreMarkedInterruptedOnce() {
        let dir = TempDir()
        let store = AuditStore(root: dir.url, remove: fakeTrash(dir))
        let done = TaskID(), running = TaskID()
        store.log(for: done).write("instruction")
        store.log(for: done).write("finished", ["outcome": "succeeded"])
        store.log(for: running).write("instruction")
        #expect(store.markUnfinishedAsInterrupted() == [running.rawValue])
        #expect(store.log(for: running).records().last?["outcome"]?.stringValue == "interrupted")
        #expect(store.markUnfinishedAsInterrupted().isEmpty)
    }

    @Test func pruneTrashesOldLogsButKeepsTheRunningTask() throws {
        let dir = TempDir()
        let root = dir.folder("tasks")
        let store = AuditStore(root: root, remove: fakeTrash(dir))
        let old = TaskID(), fresh = TaskID(), running = TaskID()
        for id in [old, fresh, running] { store.log(for: id).write("instruction") }
        let longAgo = Date().addingTimeInterval(-40 * 24 * 3600)
        for id in [old, running] { try age(root.appendingPathComponent(id.rawValue), to: longAgo) }
        store.prune(keep: [running.rawValue])
        let left = Set(store.taskDirectories().map(\.lastPathComponent))
        #expect(left == [fresh.rawValue, running.rawValue])
    }
}

// MARK: - Live model adapter

/// Plays back recorded stream events and records the requests. A `.hang` stream sends nothing
/// and ends only when its consumer stops listening.
final class FakeStreamer: MessagesStreaming {
    enum Script: Sendable {
        case events([StreamEvent])
        case hang
    }

    private let state: Mutex<(scripts: [Script], requests: [MessagesRequest],
                              hanging: [AsyncThrowingStream<StreamEvent, Error>.Continuation])>
    private let changes = Changes()

    init(_ scripts: [Script]) { state = Mutex((scripts, [], [])) }

    var requests: [MessagesRequest] { state.withLock { $0.requests } }

    /// Returns once `count` hanging streams were handed out.
    func waitForHangs(_ count: Int = 1) async {
        while true {
            let generation = changes.generation
            if state.withLock({ $0.hanging.count }) >= count || Task.isCancelled { return }
            await changes.wait(after: generation)
        }
    }

    func stream(_ request: MessagesRequest) -> AsyncThrowingStream<StreamEvent, Error> {
        let script = state.withLock { s -> Script in
            s.requests.append(request)
            return s.scripts.isEmpty ? .events([]) : s.scripts.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            switch script {
            case .events(let events):
                for e in events { continuation.yield(e) }
                continuation.finish()
            case .hang:
                state.withLock { $0.hanging.append(continuation) }
                changes.signal()
            }
        }
    }
}

@Suite(.timeLimit(.minutes(5))) struct LiveAutopilotModelTests {
    static let content = #"[{"type":"text","text":"On it."},{"type":"tool_use","id":"toolu_1","name":"files_list","input":{"path":"~/Desktop"}}]"#

    @Test func mapsAStreamedTurn() async throws {
        let usage = Usage(inputTokens: 1200, outputTokens: 80, cacheReadInputTokens: 900)
        let streamer = FakeStreamer([.events([
            .textDelta("On "), .textDelta("it."),
            .toolUse(id: "toolu_1", name: "files_list", inputJSON: Data(#"{"path":"~/Desktop"}"#.utf8)),
            .turnEnded(stopReason: "tool_use", rawContent: Data(Self.content.utf8), usage: usage),
        ])])
        let model = LiveAutopilotModel(client: streamer)
        let tools: [JSON] = [["name": "files_list"]]
        let turn = try await model.turn(AutopilotModelRequest(purpose: .act, system: "s", messages: [["role": "user", "content": "x"]], tools: tools))
        #expect(turn.text == "On it.")
        #expect(turn.toolCalls == [AutopilotToolCall(id: "toolu_1", name: "files_list", inputJSON: Data(#"{"path":"~/Desktop"}"#.utf8))])
        #expect(turn.stopReason == "tool_use")
        #expect(turn.usage == usage)
        #expect(turn.rawContent == (try JSON.parse(Self.content)))

        // Request shape: Opus 5.5 with tools, streaming, adaptive thinking, the refusal fallback.
        let request = try #require(streamer.requests.first)
        #expect(request.model == .opus)
        let body = request.body
        #expect(body["model"]?.stringValue == "claude-opus-5-5")
        #expect(body["stream"] == true)
        #expect(body["tools"] == .array(tools))
        #expect(body["thinking"]?["type"]?.stringValue == "adaptive")
        #expect(body["fallbacks"]?.stringValue == "default")
        #expect(request.betaHeader == "server-side-fallback-2026-07-01")
        for forbidden in ["temperature", "top_p", "top_k", "tool_choice"] { #expect(body[forbidden] == nil) }
    }

    @Test func verifyAndClassifyUseHaikuWithoutTools() async throws {
        let end = StreamEvent.turnEnded(stopReason: "end_turn", rawContent: Data(#"[{"type":"text","text":"{\"ok\":true}"}]"#.utf8), usage: Usage())
        let streamer = FakeStreamer([.events([.textDelta(#"{"ok":true}"#), end]), .events([.textDelta("{}"), end])])
        let model = LiveAutopilotModel(client: streamer)
        _ = try await model.turn(AutopilotModelRequest(purpose: .verify, system: "v", messages: [], tools: [["name": "x"]]))
        _ = try await model.turn(AutopilotModelRequest(purpose: .classify, system: "c", messages: []))
        for request in streamer.requests {
            #expect(request.body["model"]?.stringValue == "claude-haiku-5-5")
            #expect(request.body["tools"] == nil)
            #expect(request.body["fallbacks"] == nil)
            #expect(request.body["output_config"]?["effort"]?.stringValue == "low")
        }
        #expect(model.modelID(for: .verify, escalated: false) == "claude-haiku-5-5")
    }

    @Test func fallsBackToTheDefaultModelWhenHaikuIsUnavailable() async throws {
        let notFound = StreamEvent.failed(.api(status: 404, type: "not_found_error", message: "model: claude-haiku-5-5"))
        let end = StreamEvent.turnEnded(stopReason: "end_turn", rawContent: Data("[]".utf8), usage: Usage())
        let streamer = FakeStreamer([.events([notFound]), .events([end]), .events([end])])
        let model = LiveAutopilotModel(client: streamer)
        _ = try await model.turn(AutopilotModelRequest(purpose: .verify, system: "v", messages: []))
        _ = try await model.turn(AutopilotModelRequest(purpose: .classify, system: "c", messages: []))
        #expect(streamer.requests.map(\.model) == [.haiku, .opus, .opus])
        #expect(model.modelID(for: .classify, escalated: false) == "claude-opus-5-5")
    }

    @Test func apiErrorsSurface() async {
        let streamer = FakeStreamer([.events([.failed(.missingKey)])])
        await #expect(throws: AutopilotModelError.api(.missingKey)) {
            _ = try await LiveAutopilotModel(client: streamer).turn(AutopilotModelRequest(purpose: .act, system: "", messages: []))
        }
    }

    @Test func cancellingEndsAStreamInFlightQuickly() async {
        let streamer = FakeStreamer([.hang])
        let model = LiveAutopilotModel(client: streamer)
        let task = Task { try await model.turn(AutopilotModelRequest(purpose: .act, system: "", messages: [])) }
        await streamer.waitForHangs()
        let clock = ContinuousClock()
        let start = clock.now
        task.cancel()
        let result = await task.result
        #expect(clock.now - start < .milliseconds(500))
        #expect(throws: CancellationError.self) { try result.get() }
    }

    /// v2 parsed helper replies leniently (prose and code fences tolerated) and the verifier
    /// treated an unparsable reply as success. r3 asks for structured outputs, so a reply that is
    /// not exactly the schema is a failure (fail closed); this replaces `jsonReplyTolerance`.
    @Test func structuredRepliesAreParsedStrictly() {
        let schema = Prompts.classifyInjectionSchema
        #expect(StructuredReply.object(from: #"{"injection": false, "passage": "", "reason": "quoted"}"#, schema: schema)?["injection"] == false)
        #expect(StructuredReply.object(from: "```json\n{\"injection\": false, \"passage\": \"\", \"reason\": \"x\"}\n```", schema: schema) == nil)
        #expect(StructuredReply.object(from: #"{"injection": "no", "passage": "", "reason": "x"}"#, schema: schema) == nil)
        #expect(StructuredReply.object(from: #"{"injection": false, "passage": ""}"#, schema: schema) == nil)
        #expect(StructuredReply.object(from: #"{"injection": false, "passage": "", "reason": "x", "extra": 1}"#, schema: schema) == nil)
        let action = Prompts.classifyActionSchema
        #expect(StructuredReply.object(from: #"{"effect": "outward", "reason": "x"}"#, schema: action) != nil)
        #expect(StructuredReply.object(from: #"{"effect": "harmless", "reason": "x"}"#, schema: action) == nil)
        #expect(StructuredReply.object(from: "no json here", schema: action) == nil)
    }
}
