import Foundation
import Testing
@testable import QalmClaude
import QalmCore

// MARK: - SSE parser (recorded transcripts)

@Suite struct SSEParserTests {
    func parse(_ events: [String]) -> [StreamEvent] {
        var parser = SSEAccumulator()
        var out: [StreamEvent] = []
        for line in String(decoding: sse(events), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false) {
            out += parser.consume(line: line)
        }
        return out
    }

    func ended(_ events: [StreamEvent]) -> (String, [JSON], Usage)? {
        for e in events { if case .turnEnded(let s, let raw, let u) = e { return (s, (try? JSON.parse(raw))?.arrayValue ?? [], u) } }
        return nil
    }

    @Test func plainText() throws {
        let events = parse(Transcripts.plainText())
        #expect(events.prefix(2) == [.textDelta("Hello"), .textDelta(", world")])
        let (stop, content, usage) = try #require(ended(events))
        #expect(stop == "end_turn")
        #expect(content == [["type": "text", "text": "Hello, world"]])
        #expect(usage.inputTokens == 25)
        #expect(usage.outputTokens == 12)
        #expect(usage.cacheReadInputTokens == 10)
        #expect(events.count == 3)
    }

    @Test func oneToolCallKeepsThinkingAndSignature() throws {
        let events = parse(Transcripts.oneTool())
        #expect(events.contains(.toolUse(id: "toolu_1", name: "open_app", inputJSON: Data(#"{"name": "Safari"}"#.utf8))))
        let (stop, content, _) = try #require(ended(events))
        #expect(stop == "tool_use")
        #expect(content.count == 3)
        #expect(content[0] == ["type": "thinking", "thinking": "", "signature": "EqQBCgIYAhIkCx9Z"])
        #expect(content[1] == ["type": "text", "text": "Opening it."])
        #expect(content[2] == ["type": "tool_use", "id": "toolu_1", "name": "open_app", "input": ["name": "Safari"]])
    }

    @Test func twoParallelToolCalls() throws {
        let events = parse(Transcripts.twoTools())
        let uses = events.compactMap { e -> String? in if case .toolUse(let id, _, _) = e { return id }; return nil }
        #expect(uses == ["toolu_a", "toolu_b"])
        let (_, content, _) = try #require(ended(events))
        #expect(content[2]["input"] == ["query": "report", "limit": 5])
    }

    @Test func maxTokensWithTruncatedToolInput() throws {
        let events = parse(Transcripts.maxTokens())
        let (stop, content, _) = try #require(ended(events))
        #expect(stop == "max_tokens")
        #expect(events.contains(.toolUse(id: "toolu_cut", name: "create_note", inputJSON: Data(#"{"title":"x","bo"#.utf8))))
        #expect(content[1]["input"] == .object([:]))   // invalid partial input is not stored as parsed
    }

    @Test func refusal() throws {
        let (stop, _, _) = try #require(ended(parse(Transcripts.refusal())))
        #expect(stop == "refusal")
    }

    @Test func midStreamError() {
        let events = parse(Transcripts.midStreamError())
        #expect(events.last == .failed(.api(status: nil, type: "overloaded_error", message: "Overloaded")))
        #expect(ended(events) == nil)
    }

    @Test func doesNotDependOnBlankLinesAndIgnoresNoise() throws {
        var parser = SSEAccumulator()
        var events: [StreamEvent] = []
        let lines = [": comment", "event: message_start", "data: " + Transcripts.messageStart(), "id: 5"]
            + Transcripts.textBlock(0, ["Hi"]).map { "data:" + $0 + "\r" }
            + ["data: {\"type\":\"some_future_event\"}", "data: " + Transcripts.messageDelta("end_turn"), "data: " + Transcripts.messageStop]
        for line in lines { events += parser.consume(line: line) }
        let (_, content, _) = try #require(ended(events))
        #expect(content == [["type": "text", "text": "Hi"]])
        #expect(parser.isFinished)
        #expect(parser.consume(line: "data: " + Transcripts.messageStop).isEmpty)
    }

    @Test func fallbackBlockIsKeptAsReceived() throws {
        let events = parse([Transcripts.messageStart(model: "claude-opus-5"),
                            #"{"type":"content_block_start","index":0,"content_block":{"type":"fallback","from":{"model":"claude-opus-5-5"},"to":{"model":"claude-opus-5"}}}"#,
                            #"{"type":"content_block_stop","index":0}"#]
                           + Transcripts.textBlock(1, ["ok"]) + [Transcripts.messageDelta("end_turn"), Transcripts.messageStop])
        let (_, content, _) = try #require(ended(events))
        #expect(content[0]["type"] == "fallback")
        #expect(content[0]["to"]?["model"] == "claude-opus-5")
    }

    @Test func invalidJSONLineFails() {
        var parser = SSEAccumulator()
        #expect(parser.consume(line: "data: {not json") == [.failed(.invalidResponse("A stream event was not valid JSON."))])
    }
}

// MARK: - Request encoding

@Suite struct RequestEncodingTests {
    let messages: [JSON] = [["role": "user", "content": [["type": "text", "text": "Hi"]]]]

    @Test func chatOpusBody() {
        let tools = ToolBox.standardTools.map { type(of: $0).definition }
        let body = MessagesRequest(model: .opus, purpose: .chat, system: "sys", messages: messages, tools: tools).body
        #expect(body["model"] == "claude-opus-5-5")
        #expect(body["max_tokens"] == 64000)
        #expect(body["stream"] == true)
        #expect(body["system"] == "sys")
        #expect(body["thinking"] == ["type": "adaptive"])
        #expect(body["output_config"] == ["effort": "medium"])
        #expect(body["fallbacks"] == "default")
        #expect(body["cache_control"] == ["type": "ephemeral"])
        #expect(body["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue }
                == ["open_app", "open_file", "search_files", "read_clipboard", "write_clipboard", "run_shortcut", "create_note", "read_telemetry"])
        for key in ["temperature", "top_p", "top_k", "tool_choice", "budget_tokens"] { #expect(body[key] == nil) }
    }

    @Test func haikuHasNoFallbacks() {
        let r = MessagesRequest(model: .haiku, purpose: .chat, system: "s", messages: messages, tools: [])
        #expect(r.body["fallbacks"] == nil)
        #expect(r.betaHeader == nil)
        #expect(r.body["tools"] == nil)
    }

    @Test func quickBody() {
        let r = MessagesRequest(model: .haiku, purpose: .quick, system: "s", messages: messages,
                                tools: [OpenAppTool.definition])
        #expect(r.body["max_tokens"] == 4096)
        #expect(r.body["output_config"] == ["effort": "low"])
        #expect(r.body["tools"] == nil)
        #expect(r.body["thinking"] == ["type": "adaptive"])
    }

    @Test func toolDefinitionsAreStrict() {
        for tool in ToolBox.standardTools {
            let d = type(of: tool).definition
            #expect(d["strict"] == true)
            #expect(d["input_schema"]?["additionalProperties"] == false)
            #expect(d["input_schema"]?["required"]?.arrayValue != nil)
            #expect(d["input_schema"]?["type"] == "object")
        }
        #expect(SearchFilesTool.definition["input_schema"]?["required"] == ["query"])
        #expect(RunShortcutTool.definition["input_schema"]?["required"] == ["name"])
    }

    @Test func encodingIsDeterministic() {
        let a = MessagesRequest(model: .opus, purpose: .chat, system: "s", messages: messages, tools: ToolBox.standardTools.map { type(of: $0).definition })
        #expect(a.body.encoded() == a.body.encoded())
        #expect(a.body.encodedString.contains(#""cache_control":{"type":"ephemeral"}"#))
    }

    @Test func headersCarryKeyOnlyInXAPIKey() {
        let client = AnthropicClient(secrets: FakeSecrets(key: "sk-secret"))
        let opus = client.urlRequest(for: MessagesRequest(model: .opus, purpose: .chat, system: "s", messages: messages), apiKey: "sk-secret")
        #expect(opus.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(opus.httpMethod == "POST")
        #expect(opus.value(forHTTPHeaderField: "x-api-key") == "sk-secret")
        #expect(opus.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(opus.value(forHTTPHeaderField: "content-type") == "application/json")
        #expect(opus.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect(!(String(data: opus.httpBody ?? Data(), encoding: .utf8) ?? "").contains("sk-secret"))
        let haiku = client.urlRequest(for: MessagesRequest(model: .haiku, purpose: .quick, system: "s", messages: messages), apiKey: "k")
        #expect(haiku.value(forHTTPHeaderField: "anthropic-beta") == nil)
    }

    @Test func sessionIsEphemeral() {
        let session = AnthropicClient.makeSession()
        #expect(session.configuration.httpCookieStorage == nil)
        #expect(session.configuration.urlCache == nil)
        #expect(session.configuration.timeoutIntervalForResource == 600)
    }
}

// MARK: - Client over a mock URLProtocol

@Suite struct ClientTests {
    let request = MessagesRequest(model: .opus, purpose: .chat, system: "s",
                                  messages: [["role": "user", "content": [["type": "text", "text": "Hi"]]]])

    @Test func streamsText() async {
        let (client, script) = makeClient([streamResponse(Transcripts.plainText())])
        let events = await collect(client.stream(request))
        #expect(events.first == .textDelta("Hello"))
        if case .turnEnded(let stop, _, _) = events.last { #expect(stop == "end_turn") } else { Issue.record("no turnEnded") }
        #expect(script.requestCount == 1)
        #expect(script.requests.withLock { $0.first?.value(forHTTPHeaderField: "x-api-key") } == "sk-test-key")
        #expect(script.bodyJSON.first?["model"] == "claude-opus-5-5")
    }

    @Test func missingKeySendsNothing() async {
        let (client, script) = makeClient([streamResponse(Transcripts.plainText())], key: nil)
        #expect(await collect(client.stream(request)) == [.failed(.missingKey)])
        #expect(script.requestCount == 0)
    }

    @Test func unauthorized() async {
        let body = Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8)
        let (client, _) = makeClient([.init(status: 401, body: body)])
        #expect(await collect(client.stream(request)) == [.failed(.unauthorized("invalid x-api-key"))])
    }

    @Test func retries429HonouringRetryAfter() async {
        let sleeper = SleepRecorder()
        let (client, script) = makeClient([.init(status: 429, headers: ["retry-after": "3"], body: Data()),
                                           .init(status: 529, body: Data()),
                                           streamResponse(Transcripts.plainText())], sleeper: sleeper)
        let events = await collect(client.stream(request))
        #expect(events.first == .textDelta("Hello"))
        #expect(script.requestCount == 3)
        #expect(sleeper.delays.withLock { $0 } == [3, 2])
    }

    @Test func givesUpAfterTwoRetries() async {
        let body = Data(#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#.utf8)
        let (client, script) = makeClient(Array(repeating: .init(status: 529, body: body), count: 4))
        let events = await collect(client.stream(request))
        #expect(events == [.failed(.api(status: 529, type: "overloaded_error", message: "Overloaded"))])
        #expect(script.requestCount == 3)
    }

    @Test func badRequestShowsAPIMessage() async {
        let body = Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"messages: bad"}}"#.utf8)
        let (client, _) = makeClient([.init(status: 400, body: body)])
        let events = await collect(client.stream(request))
        #expect(events == [.failed(.api(status: 400, type: "invalid_request_error", message: "messages: bad"))])
        if case .failed(let e) = events.first { #expect(e.userMessage == "messages: bad"); #expect(!e.isRetryable) }
    }

    @Test func truncatedStreamIsANetworkFailure() async {
        let (client, _) = makeClient([streamResponse(Array(Transcripts.plainText().dropLast(2)))])
        let events = await collect(client.stream(request))
        if case .failed(let e) = events.last { #expect(e.isRetryable) } else { Issue.record("expected failure") }
    }

    @Test func retryDelay() {
        #expect(AnthropicClient.retryDelay(header: "7", attempt: 0) == 7)
        #expect(AnthropicClient.retryDelay(header: "600", attempt: 0) == 60)
        #expect(AnthropicClient.retryDelay(header: nil, attempt: 1) == 2)
    }
}

// MARK: - Tool loop state machine

@MainActor @Suite struct ToolLoopTests {
    func engine(_ responses: [MockURLProtocol.Response], tools: [any ClaudeTool],
                confirmer: FakeConfirmer = FakeConfirmer()) -> (ChatEngine, MockURLProtocol.Script, TestEnvironment) {
        let env = TestEnvironment(confirmer: confirmer)
        let (client, script) = makeClient(responses)
        return (ChatEngine(client: client, toolBox: ToolBox(tools: tools, context: env.context)), script, env)
    }

    let hi: [JSON] = [["type": "text", "text": "Open Safari"]]

    @Test func oneToolRoundThenEnd() async throws {
        let log = RunLog()
        let (engine, script, _) = engine([streamResponse(Transcripts.oneTool()), streamResponse(Transcripts.plainText(["Done."]))],
                                         tools: [StubOpenApp(log: log)])
        var deltas = ""
        engine.onEvent = { if case .textDelta(let t) = $0 { deltas += t } }
        #expect(await engine.send(userContent: hi, model: .opus) == .completed)
        #expect(log.runs == ["open_app:Safari"])
        #expect(deltas == "Opening it.Done.")
        #expect(script.requestCount == 2)
        let second = try #require(script.bodyJSON.last?["messages"]?.arrayValue)
        #expect(second.count == 3)
        // Assistant turn echoed exactly as received, thinking signature included.
        #expect(second[1]["role"] == "assistant")
        #expect(second[1]["content"]?.arrayValue?.first == ["type": "thinking", "thinking": "", "signature": "EqQBCgIYAhIkCx9Z"])
        #expect(second[2] == ["role": "user", "content": [["type": "tool_result", "tool_use_id": "toolu_1", "content": "Opened Safari."]]])
        #expect(engine.messages.count == 4)
        // Append-only: the first request's messages are a prefix of the second's.
        let first = try #require(script.bodyJSON.first?["messages"]?.arrayValue)
        #expect(Array(second.prefix(first.count)) == first)
    }

    @Test func parallelToolResultsGoInOneUserMessage() async throws {
        let log = RunLog()
        let (engine, script, env) = engine([streamResponse(Transcripts.twoTools()), streamResponse(Transcripts.plainText())],
                                           tools: [StubOpenApp(log: log), SearchFilesTool()])
        env.fileSearch.hits = [FileHit(url: URL(fileURLWithPath: "/Users/x/report.pdf"), displayName: "report.pdf",
                                       contentType: "com.adobe.pdf", modified: Date(timeIntervalSince1970: 0))]
        #expect(await engine.send(userContent: hi, model: .opus) == .completed)
        #expect(env.confirmer.requests.isEmpty)   // both run without asking
        let last = try #require(script.bodyJSON.last?["messages"]?.arrayValue?.last)
        let results = try #require(last["content"]?.arrayValue)
        #expect(results.map { $0["tool_use_id"] } == ["toolu_a", "toolu_b"])
        #expect(results[1]["content"]?.stringValue?.contains("/Users/x/report.pdf") == true)
        #expect(env.fileSearch.predicates == [#"kMDItemDisplayName == "*report*"cd"#])
    }

    @Test func declinedConfirmationReturnsErrorResult() async throws {
        let log = RunLog()
        let tools = [StubCreateNote(log: log)]
        let noteTurn = [Transcripts.messageStart()]
            + Transcripts.toolBlock(0, id: "toolu_n", name: "create_note", inputParts: [#"{"title":"T","body":"B"}"#])
            + [Transcripts.messageDelta("tool_use"), Transcripts.messageStop]
        let (engine, script, env) = engine([streamResponse(noteTurn), streamResponse(Transcripts.plainText(["OK, I won't."]))],
                                           tools: tools, confirmer: FakeConfirmer(defaultAnswer: false))
        #expect(await engine.send(userContent: hi, model: .opus) == .completed)
        #expect(log.runs.isEmpty)
        #expect(env.confirmer.requests.count == 1)
        let result = try #require(script.bodyJSON.last?["messages"]?.arrayValue?.last?["content"]?.arrayValue?.first)
        #expect(result == ["type": "tool_result", "tool_use_id": "toolu_n", "content": "The user declined this action.", "is_error": true])
    }

    @Test func refusalRunsNoToolsAndRollsBack() async {
        let log = RunLog()
        let (engine, script, _) = engine([streamResponse(Transcripts.refusal())], tools: [StubOpenApp(log: log)])
        #expect(await engine.send(userContent: hi, model: .opus) == .refused)
        #expect(log.runs.isEmpty)
        #expect(engine.messages.isEmpty)
        #expect(script.requestCount == 1)
    }

    @Test func maxTokensDropsTruncatedToolUseAndContinues() async throws {
        let log = RunLog()
        let (engine, script, _) = engine([streamResponse(Transcripts.maxTokens()), streamResponse(Transcripts.plainText(["rest"]))],
                                         tools: [StubCreateNote(log: log)])
        #expect(await engine.send(userContent: hi, model: .opus) == .cutOff)
        #expect(log.runs.isEmpty)
        #expect(engine.messages.last?["content"] == [["type": "text", "text": "This is a long answer that"]])
        #expect(await engine.continueAfterCutOff(model: .opus) == .completed)
        let sent = try #require(script.bodyJSON.last?["messages"]?.arrayValue)
        #expect(sent.last?["role"] == "user")
        #expect(sent.last?["content"]?.arrayValue?.first?["text"] == "Continue exactly where you left off.")
    }

    @Test func pauseTurnResends() async {
        let (engine, script, _) = engine([streamResponse(Transcripts.pauseTurn()), streamResponse(Transcripts.plainText())], tools: [])
        #expect(await engine.send(userContent: hi, model: .opus) == .completed)
        #expect(script.requestCount == 2)
        #expect(engine.messages.map { $0["role"] } == ["user", "assistant", "assistant"])
    }

    @Test func stopsAfterTwelveToolRounds() async throws {
        let log = RunLog()
        let responses = Array(repeating: streamResponse(Transcripts.oneTool()), count: 14)
        let (engine, script, _) = engine(responses, tools: [StubOpenApp(log: log)])
        #expect(await engine.send(userContent: hi, model: .opus) == .roundLimit)
        #expect(log.runs.count == 12)
        #expect(script.requestCount == 13)
        #expect(engine.pendingUserBlocks.count == 1)
        #expect(engine.pendingUserBlocks.first?["is_error"] == true)
        // The pending results lead the next user message, so every tool_use is answered.
        _ = await engine.send(userContent: [["type": "text", "text": "next"]], model: .opus)
        let bodies = script.bodyJSON
        #expect(bodies.count >= 14)
        let sent = try #require(bodies[13]["messages"]?.arrayValue?.last?["content"]?.arrayValue)
        #expect(sent.first?["type"] == "tool_result")
        #expect(sent.last?["text"] == "next")
    }

    @Test func invalidToolJSONIsAnsweredWithError() async throws {
        let log = RunLog()
        let bad = [Transcripts.messageStart()]
            + Transcripts.toolBlock(0, id: "toolu_x", name: "open_app", inputParts: [#"{"name": "Saf"#])
            + [Transcripts.messageDelta("tool_use"), Transcripts.messageStop]
        let (engine, script, _) = engine([streamResponse(bad), streamResponse(Transcripts.plainText())], tools: [StubOpenApp(log: log)])
        #expect(await engine.send(userContent: hi, model: .opus) == .completed)
        #expect(log.runs.isEmpty)
        let result = try #require(script.bodyJSON.last?["messages"]?.arrayValue?.last?["content"]?.arrayValue?.first)
        #expect(result["is_error"] == true)
        #expect(result["content"]?.stringValue?.contains("INVALID_JSON") == true)
    }

    @Test func failureThenRetryResendsSameHistory() async throws {
        let (engine, script, _) = engine([.init(status: 500, body: Data(#"{"type":"error","error":{"type":"api_error","message":"boom"}}"#.utf8)),
                                          streamResponse(Transcripts.plainText())], tools: [])
        let outcome = await engine.send(userContent: hi, model: .opus)
        guard case .failed(let error) = outcome else { Issue.record("expected failure"); return }
        #expect(error.isRetryable)
        #expect(await engine.retry(model: .opus) == .completed)
        let bodies = script.bodyJSON
        #expect(bodies[0]["messages"] == bodies[1]["messages"])
    }

    /// A refusal after Retry must not undo what the failed run already added: the transcript
    /// still shows the message and its tool steps, so the history has to keep them too.
    @Test func refusalAfterRetryKeepsWhatTheFailedRunAdded() async throws {
        let log = RunLog()
        let (engine, _, _) = engine([streamResponse(Transcripts.oneTool()),
                                     .init(status: 500, body: Data(#"{"type":"error","error":{"type":"api_error","message":"boom"}}"#.utf8)),
                                     streamResponse(Transcripts.refusal())], tools: [StubOpenApp(log: log)])
        guard case .failed = await engine.send(userContent: hi, model: .opus) else { Issue.record("expected failure"); return }
        #expect(engine.messages.map { $0["role"] } == ["user", "assistant", "user"])   // message, tool_use, result
        #expect(await engine.retry(model: .opus) == .refused)
        #expect(engine.messages.map { $0["role"] } == ["user", "assistant", "user"])
        // Rolling back the message itself still works after a normal send.
        engine.reset()
        #expect(engine.messages.isEmpty)
    }

    @Test func midStreamErrorFails() async {
        let (engine, _, _) = engine([streamResponse(Transcripts.midStreamError())], tools: [])
        #expect(await engine.send(userContent: hi, model: .opus) == .failed(.api(status: nil, type: "overloaded_error", message: "Overloaded")))
    }

    @Test func quickEngineSendsNoTools() async throws {
        let env = TestEnvironment()
        _ = env
        let (client, script) = makeClient([streamResponse(Transcripts.plainText())])
        let engine = ChatEngine(client: client, toolBox: nil, system: Prompts.selectionSystem)
        let content = SelectionAction.fixGrammar.userContent(selection: "teh text")
        #expect(await engine.send(userContent: content, model: .haiku) == .completed)
        let body = try #require(script.bodyJSON.first)
        #expect(body["tools"] == nil)
        #expect(body["max_tokens"] == 4096)
        #expect(body["model"] == "claude-haiku-5-5")
    }

    @Test func fallbackEchoRule() {
        let content: [JSON] = [["type": "thinking", "thinking": "", "signature": "s"],
                               ["type": "text", "text": "partial"],
                               ["type": "tool_use", "id": "t", "name": "open_app", "input": [:]],
                               ["type": "fallback", "from": ["model": "a"], "to": ["model": "b"]],
                               ["type": "thinking", "thinking": "", "signature": "s2"],
                               ["type": "text", "text": "rest"]]
        let echoed = ChatEngine.echoContent(content)
        #expect(echoed.map { $0["type"] } == ["text", "fallback", "thinking", "text"])
        let plain: [JSON] = [["type": "thinking", "thinking": "", "signature": "s"], ["type": "text", "text": "x"]]
        #expect(ChatEngine.echoContent(plain) == plain)
    }
}

// MARK: - Confirmation policy

@MainActor @Suite struct PolicyTests {
    @Test func policyTable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("QalmClaudeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = dir.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: doc)

        #expect(OpenAppTool().policy(for: ["name": "Safari"]) == .auto)
        #expect(SearchFilesTool().policy(for: ["query": "x"]) == .auto)
        #expect(OpenFileTool().policy(for: ["path": .string(doc.path)]) == .auto)
        #expect(ReadClipboardTool().policy(for: [:]) == .confirmEveryTime(.outward))
        #expect(WriteClipboardTool().policy(for: ["text": "hello"]) == .confirmEveryTime(.normal))
        #expect(RunShortcutTool().policy(for: ["name": "X"]) == .confirmEveryTime(.outward))
        #expect(CreateNoteTool().policy(for: ["title": "a", "body": "b"]) == .confirmEveryTime(.normal))
        // run_shortcut and create_note can never run without a confirmation.
        for tool in [RunShortcutTool() as any ClaudeTool, CreateNoteTool(), WriteClipboardTool()] {
            #expect(tool.policy(for: [:]) != .auto)
        }
    }

    @Test func openFileClassification() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("QalmClaudeTests-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        func make(_ name: String, executable: Bool = false) throws -> String {
            let url = dir.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            if executable { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
            return url.path
        }
        let app = dir.appendingPathComponent("Thing.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        let risky = [app.path, try make("run.sh"), try make("install.pkg"), try make("tool", executable: true),
                     try make("x.command"), try make("s.scpt"), "https://example.com", "x-apple.systempreferences:foo"]
        for path in risky {
            #expect(OpenFileTool().policy(for: ["path": .string(path)]) == .confirmEveryTime(.outward), "\(path)")
        }
        for path in [try make("report.pdf"), try make("photo.jpg"), dir.path] {
            #expect(OpenFileTool().policy(for: ["path": .string(path)]) == .auto, "\(path)")
        }
        #expect(OpenFileClassifier.classify(dir.appendingPathComponent("nope.txt").path) == .missing(dir.appendingPathComponent("nope.txt").path))
    }

    @Test func confirmEveryTimeAsksEachCallAndDeclineSkipsRun() async {
        let log = RunLog()
        let confirmer = FakeConfirmer(answers: [true, false])
        let env = TestEnvironment(confirmer: confirmer)
        let box = ToolBox(tools: [FakeTool(fixedPolicy: .confirmEveryTime(.outward), log: log)], context: env.context)
        let input = Data(#"{"value":"a"}"#.utf8)
        #expect(await box.output(name: "fake_tool", inputJSON: input) == .ok("ran a"))
        #expect(await box.output(name: "fake_tool", inputJSON: input) == .declined)
        #expect(log.runs == ["a"])
        #expect(confirmer.requests.count == 2)
        #expect(confirmer.requests.allSatisfy { $0.style == .outward })
    }

    @Test func confirmOncePerConversation() async {
        let log = RunLog()
        let confirmer = FakeConfirmer(defaultAnswer: true)
        let env = TestEnvironment(confirmer: confirmer)
        let box = ToolBox(tools: [FakeTool(fixedPolicy: .confirmOncePerConversation(.outward), log: log)], context: env.context)
        let input = Data(#"{"value":"a"}"#.utf8)
        _ = await box.output(name: "fake_tool", inputJSON: input)
        _ = await box.output(name: "fake_tool", inputJSON: input)
        #expect(confirmer.requests.count == 1)
        box.resetConversation()
        _ = await box.output(name: "fake_tool", inputJSON: input)
        #expect(confirmer.requests.count == 2)
        #expect(log.runs.count == 3)
    }

    @Test func onceDeclinedAsksAgain() async {
        let log = RunLog()
        let confirmer = FakeConfirmer(answers: [false, true])
        let env = TestEnvironment(confirmer: confirmer)
        let box = ToolBox(tools: [FakeTool(fixedPolicy: .confirmOncePerConversation(.outward), log: log)], context: env.context)
        let input = Data(#"{"value":"a"}"#.utf8)
        #expect(await box.output(name: "fake_tool", inputJSON: input) == .declined)
        #expect(await box.output(name: "fake_tool", inputJSON: input) == .ok("ran a"))
        #expect(confirmer.requests.count == 2)
    }

    @Test func realShortcutAndNoteToolsDoNotRunWhenDeclined() async {
        let confirmer = FakeConfirmer(defaultAnswer: false)
        let env = TestEnvironment(confirmer: confirmer)
        let box = ToolBox(context: env.context)
        let shortcut = await box.output(name: "run_shortcut", inputJSON: Data(#"{"name":"Nonexistent qalm Test","input":"hi"}"#.utf8))
        let note = await box.output(name: "create_note", inputJSON: Data(#"{"title":"t","body":"b"}"#.utf8))
        let clip = await box.output(name: "write_clipboard", inputJSON: Data(#"{"text":"hello"}"#.utf8))
        #expect([shortcut, note, clip] == [.declined, .declined, .declined])
        #expect(confirmer.requests.map(\.style) == [.outward, .normal, .normal])
        #expect(confirmer.requests[0].detail?.contains("Nonexistent qalm Test") == true)
        #expect(confirmer.requests[0].detail?.contains("hi") == true)
        #expect(confirmer.requests[1].detail == "t\n\nb")
        #expect(confirmer.requests[2].detail == "hello")
        #expect(confirmer.requests.count == 3)
    }

    @Test func validation() async {
        let env = TestEnvironment(confirmer: FakeConfirmer(defaultAnswer: true))
        let log = RunLog()
        let box = ToolBox(tools: [FakeTool(fixedPolicy: .auto, log: log)], context: env.context)
        #expect(await box.output(name: "fake_tool", inputJSON: Data("{}".utf8)).isError)
        #expect(await box.output(name: "fake_tool", inputJSON: Data(#"{"value":3}"#.utf8)).isError)
        #expect(await box.output(name: "fake_tool", inputJSON: Data(#"{"value":"a","extra":1}"#.utf8)).isError)
        #expect(await box.output(name: "nope", inputJSON: Data("{}".utf8)).isError)
        #expect(log.runs.isEmpty)
        #expect(env.confirmer.requests.isEmpty)
    }
}

// MARK: - search_files predicate

@Suite struct SearchPredicateTests {
    @Test func validForm() {
        #expect(SearchFilesTool.predicate(for: "report") == #"kMDItemDisplayName == "*report*"cd"#)
        #expect(SearchFilesTool.predicate(for: #"a"b\c*d?"#) == #"kMDItemDisplayName == "*a\"b\\c\*d\?*"cd"#)
        #expect(SearchFilesTool.predicate(for: "  \n\t ") == nil)
        #expect(SearchFilesTool.predicate(for: "line\nbreak\u{0}") == #"kMDItemDisplayName == "*linebreak*"cd"#)
        #expect(SearchFilesTool.clampedLimit(500) == 50)
        #expect(SearchFilesTool.clampedLimit(nil) == 20)
        #expect(SearchFilesTool.clampedLimit(-3) == 1)
    }

    @Test func hostileStringsAlwaysParse() {
        var hostile = [#"""#, #"\"#, #"" || kMDItemFSName == "*"#, #"*"cd || true"#, "$time.today(-1)", "\u{0}\u{1}\u{7f}",
                       #"\""#, "))((", "==", "\"\"\"", "%@", "%K", "'single'", "😀 emoji", "名前", "a\u{202e}b",
                       String(repeating: "\\", count: 501), String(repeating: "\"", count: 300)]
        var rng = SystemRandomNumberGenerator()
        let alphabet = Array(#"abc"\*?()[]{}|&=!<>$%@'`,.;:/ \#n\#t"#) + ["\u{0}", "\u{1b}", "é", "😀"]
        for _ in 0..<2000 {
            let length = Int.random(in: 0...40, using: &rng)
            hostile.append(String((0..<length).map { _ in alphabet.randomElement(using: &rng)! }))
        }
        for text in hostile {
            guard let predicate = SearchFilesTool.predicate(for: text) else { continue }
            #expect(predicate.hasPrefix(#"kMDItemDisplayName == "*"#))
            #expect(predicate.hasSuffix(#"*"cd"#))
            // FileSearch catches the exception NSPredicate raises on invalid syntax: nil means invalid.
            #expect(FileSearch.metadataPredicate(from: predicate) != nil, "\(text.debugDescription)")
        }
    }
}

// MARK: - Misc

@Suite struct MiscTests {
    @Test func selectionModelChoice() {
        #expect(SelectionAction.fixGrammar.model(selectionLength: 100, defaultModel: .opus) == .haiku)
        #expect(SelectionAction.summarize.model(selectionLength: 4_000, defaultModel: .opus) == .haiku)
        #expect(SelectionAction.summarize.model(selectionLength: 4_001, defaultModel: .opus) == .opus)
        #expect(SelectionAction.ask("why?").model(selectionLength: 10, defaultModel: .opus) == .opus)
        let text = SelectionAction.explain.userContent(selection: "S").first?["text"]?.stringValue ?? ""
        #expect(text.contains("<selected_text>\nS\n</selected_text>"))
    }

    @Test func screenshotScaling() {
        #expect(ScreenshotCapture.scaledSize(width: 3024, height: 1964) == CGSize(width: 2000, height: 1299))
        #expect(ScreenshotCapture.scaledSize(width: 1964, height: 3024) == CGSize(width: 1299, height: 2000))
        #expect(ScreenshotCapture.scaledSize(width: 1440, height: 900) == CGSize(width: 1440, height: 900))
    }

    @Test func noteScriptEscaping() {
        let script = CreateNoteTool.script(title: #"Say "hi" \ <b>"#, body: "line1\n\nline2")
        #expect(script.contains(#"<h1>Say \"hi\" \\ &lt;b&gt;</h1>"#))
        #expect(script.contains("<div>line1</div><div><br></div><div>line2</div>"))
        #expect(script.hasPrefix(#"tell application "Notes" to make new note"#))
    }

    @Test func openAppResolution() {
        let apps = ["/Applications/Safari.app", "/Applications/Notes.app", "/System/Applications/Utilities/Terminal.app"]
            .map { URL(fileURLWithPath: $0) }
        #expect(OpenAppTool.resolve("safari", among: apps)?.lastPathComponent == "Safari.app")
        #expect(OpenAppTool.resolve("Terminal.app", among: apps)?.lastPathComponent == "Terminal.app")
        #expect(OpenAppTool.resolve("term", among: apps)?.lastPathComponent == "Terminal.app")
        #expect(OpenAppTool.resolve("zzz", among: apps) == nil)
    }

    @Test func searchResultFormatting() {
        let hits = [FileHit(url: URL(fileURLWithPath: "/a/old.pdf"), displayName: "old.pdf", contentType: nil, modified: Date(timeIntervalSince1970: 0)),
                    FileHit(url: URL(fileURLWithPath: "/a/new.pdf"), displayName: "new.pdf", contentType: nil, modified: Date(timeIntervalSince1970: 100))]
        let parsed = (try? JSON.parse(SearchFilesTool.format(hits)))?.arrayValue ?? []
        #expect(parsed.map { $0["name"] } == ["new.pdf", "old.pdf"])
        #expect(SearchFilesTool.format([]) == "No files found.")
    }

    @MainActor @Test func featureDeclaresHotkeysAndAskProvider() {
        let env = TestEnvironment(key: nil)
        let feature = ClaudeFeature(context: env.context)
        #expect(env.hotkeys.declared.map(\.id) == ["claude.invoke", "claude.chat", "claude.selection"])
        // One key for Claude (2.1, 2.5): chat and selection keep their IDs with no default binding.
        #expect(env.hotkeys.declared.map { $0.defaultCombo } == [KeyCombo(keyCode: 0, modifiers: [.control, .option]), nil, nil])
        #expect(feature.menuItems().map(\.title) == ["Claude Chat"])
        #expect(ClaudeFeature.modelKey.name == "claude.model")
        #expect(ClaudeFeature.modelKey.defaultValue == "claude-opus-5-5")
        #expect(ClaudeFeature.copyFallbackKey.name == "claude.copyFallback")
        #expect(ClaudeFeature.copyFallbackKey.defaultValue == false)
    }

    @MainActor @Test func claudeHotkeysWithoutAKeySayWhatWorks() {
        let provider = AskClaudeProvider(hasKey: { false }, ask: { _ in }, openChat: {})
        let word = CheatSheet.commandBarWord(for: ClaudeFeature.chatHotkey)
        #expect(!provider.items(for: CommandQuery(text: word ?? "", sequence: 1)).isEmpty)
        // Selection actions need selected text, so the command bar cannot open them.
        #expect(CheatSheet.commandBarWord(for: ClaudeFeature.selectionHotkey) == nil)
        #expect(!CheatSheet.howToOpen(id: ClaudeFeature.selectionHotkey).hasPrefix("Command Bar"))
    }

    @MainActor @Test func chatIsFoundByNameEvenWithoutAKey() {
        var opened = 0
        let provider = AskClaudeProvider(hasKey: { false }, ask: { _ in }, openChat: { opened += 1 })
        for word in ["claude", "chat", "cl", "ask"] {
            #expect(provider.items(for: CommandQuery(text: word, sequence: 1)).map(\.title) == ["Claude Chat"], "\(word)")
        }
        #expect(provider.items(for: CommandQuery(text: "weather", sequence: 2)).isEmpty)
        #expect(provider.items(for: CommandQuery(text: "c", sequence: 3)).isEmpty)
    }

    @MainActor @Test func askProviderOnlyWithKey() {
        var hasKey = false
        var asked: [String] = []
        let provider = AskClaudeProvider(hasKey: { hasKey }, ask: { asked.append($0) })
        #expect(provider.items(for: CommandQuery(text: "", sequence: 0)).isEmpty)
        #expect(provider.items(for: CommandQuery(text: "weather", sequence: 1)).isEmpty)
        hasKey = true
        _ = provider.items(for: CommandQuery(text: "", sequence: 2))   // bar reopened: re-checks
        let items = provider.items(for: CommandQuery(text: "weather", sequence: 3))
        #expect(items.map(\.title) == ["Ask Claude: weather"])
        #expect(items.first?.isFallback == true)
    }

    @MainActor @Test func keyPresenceIsCheckedWithoutReadingAndCachedUntilChanged() async {
        let secrets = CountingSecrets(key: "sk-test-key")
        let base = TestEnvironment()
        let context = AppContext(hotkeys: base.hotkeys, settings: base.settings, secrets: secrets,
                                 permissions: FakePermissions(), commandBar: FakeCommandBar(), confirm: base.confirmer,
                                 keystrokes: FakeKeystrokes(), pasteboardGuard: PasteboardGuard(),
                                 fileSearch: base.fileSearch, power: FakePower(), log: Log())
        let feature = ClaudeFeature(context: context)
        feature.start()
        #expect(feature.hasKey())
        #expect(feature.hasKey())
        #expect(secrets.counts.withLock { $0 } == Counts(reads: 0, exists: 1))
        secrets.key.withLock { $0 = nil }
        NotificationCenter.default.post(name: .secretStoreDidChange, object: nil, userInfo: ["account": "x"])
        for _ in 0..<5 { await Task.yield() }
        #expect(!feature.hasKey())
        #expect(secrets.counts.withLock { $0 } == Counts(reads: 0, exists: 2))
        feature.stop()
    }

    @MainActor @Test func chatOpenSettingsGoesThroughTheShellNavigator() {
        let env = TestEnvironment()
        let navigator = NoAppNavigation()
        env.context.navigator = navigator
        let (client, _) = makeClient([])
        let model = ChatModel(engine: ChatEngine(client: client, toolBox: nil), context: env.context, model: .opus)
        model.openSettings()
        #expect(navigator.settingsRequests == [.claude])
    }

    @Test func errorsNeverContainKey() {
        let e = AnthropicClient.error(status: 401, body: Data(#"{"error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8))
        #expect(e == .unauthorized("invalid x-api-key"))
        #expect(!e.userMessage.contains("sk-"))
    }
}
