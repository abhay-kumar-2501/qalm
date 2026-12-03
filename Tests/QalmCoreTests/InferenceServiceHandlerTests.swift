import Darwin
import Foundation
import QalmInferenceProtocol
import QalmInferenceService
import Testing

/// Service-side request validation and caps, driven on `InferenceServiceHandler` directly with raw
/// request bytes (what a compromised or buggy host could send), with `StubEngine` in place of
/// llama.cpp. No model is loaded: none is committed, and CI cannot run one.
@Suite struct InferenceServiceHandlerTests {
    private func reply<T: Codable & Sendable>(_ type: T.Type,
                                              _ invoke: (@escaping @Sendable (Data) -> Void) -> Void) async throws -> InferenceOutcome<T> {
        let data = await withCheckedContinuation { (continuation: CheckedContinuation<Data, Never>) in
            invoke { continuation.resume(returning: $0) }
        }
        return try JSONDecoder().decode(InferenceOutcome<T>.self, from: data)
    }

    private func error<T>(_ outcome: InferenceOutcome<T>) -> InferenceError? {
        if case .failure(let error) = outcome { return error }
        return nil
    }

    private func loaded(context: Int = 1_024) async throws -> (InferenceServiceHandler, StubEngine) {
        let engine = StubEngine()
        let handler = InferenceServiceHandler(engine: engine, unloadExitDelay: .seconds(60), exitProcess: {})
        let (handle, url) = try makeFakeGGUF()
        defer { try? FileManager.default.removeItem(at: url) }
        let params = InferenceCodec.encode(InferenceLoadParams(contextLength: context))
        let outcome = try await reply(InferenceModelInfo.self) { handler.loadModel(handle, params: params, reply: $0) }
        guard case .success = outcome else { throw InferenceError.modelLoadFailed }
        return (handler, engine)
    }

    private func generate(_ handler: InferenceServiceHandler, _ request: InferenceGenerateRequest) async throws -> InferenceOutcome<InferenceGenerateResult> {
        let body = InferenceCodec.encode(request)
        return try await reply(InferenceGenerateResult.self) { handler.generate(body, reply: $0) }
    }

    @Test func generatesWithinCaps() async throws {
        let (handler, _) = try await loaded()
        let outcome = try await generate(handler, InferenceGenerateRequest(prompt: "hello there", maxTokens: 8))
        guard case .success(let result) = outcome else { Issue.record("expected success, got \(outcome)"); return }
        #expect(result.text == "ok")
        #expect(result.promptTokens == 3)
    }

    @Test func refusesMalformedOversizedAndWrongVersionRequests() async throws {
        let (handler, _) = try await loaded()
        let junk = try await reply(InferenceGenerateResult.self) { handler.generate(Data("{not json".utf8), reply: $0) }
        #expect(error(junk) == .malformedRequest)

        let huge = Data(count: InferenceLimits.service.maxRequestBytes + 1)
        let tooBig = try await reply(InferenceGenerateResult.self) { handler.generate(huge, reply: $0) }
        #expect(error(tooBig) == .requestTooLarge(bytes: huge.count, limit: InferenceLimits.service.maxRequestBytes))

        var future = InferenceGenerateRequest(prompt: "hi", maxTokens: 4)
        future.version = 99
        #expect(error(try await generate(handler, future)) == .unsupportedVersion(99))
    }

    @Test func enforcesPromptAndOutputCapsInTheService() async throws {
        let limits = InferenceLimits.service
        let (handler, _) = try await loaded(context: 16_384)
        #expect(error(try await generate(handler, InferenceGenerateRequest(prompt: "", maxTokens: 4))) == .emptyPrompt)
        for bad in [0, -1, limits.maxOutputTokens + 1, Int.max, Int.min] {
            let outcome = try await generate(handler, InferenceGenerateRequest(prompt: "hi", maxTokens: bad))
            #expect(error(outcome) == .maxTokensOutOfRange(requested: bad, limit: limits.maxOutputTokens))
        }
        // Over the token cap after tokenizing (stub: one token per word plus BOS).
        let words = String(repeating: "a ", count: limits.maxPromptTokens)
        let overCap = try await generate(handler, InferenceGenerateRequest(prompt: words, maxTokens: 4))
        #expect(error(overCap) == .promptTooLong(tokens: limits.maxPromptTokens + 1, limit: limits.maxPromptTokens))
        // Over the byte cap: refused before tokenizing.
        let bytes = String(repeating: "x", count: limits.maxPromptBytes + 1)
        let overBytes = try await generate(handler, InferenceGenerateRequest(prompt: bytes, maxTokens: 4))
        #expect(error(overBytes) == .promptTooLong(tokens: nil, limit: limits.maxPromptTokens))
    }

    @Test func promptPlusOutputMustFitTheContext() async throws {
        let (handler, _) = try await loaded(context: 1_024)
        let prompt = String(repeating: "w ", count: 999)            // 1000 tokens with BOS
        let outcome = try await generate(handler, InferenceGenerateRequest(prompt: prompt, maxTokens: 100))
        #expect(error(outcome) == .promptTooLong(tokens: 1_000, limit: 924))
        let fits = try await generate(handler, InferenceGenerateRequest(prompt: prompt, maxTokens: 24))
        #expect(error(fits) == nil)
    }

    @Test func refusesBadSamplingParameters() async throws {
        let (handler, _) = try await loaded()
        let cases: [InferenceGenerateRequest] = [
            InferenceGenerateRequest(prompt: "hi", maxTokens: 4, temperature: -0.1),
            InferenceGenerateRequest(prompt: "hi", maxTokens: 4, temperature: 2.5),
            InferenceGenerateRequest(prompt: "hi", maxTokens: 4, stop: Array(repeating: "x", count: 9)),
            InferenceGenerateRequest(prompt: "hi", maxTokens: 4, stop: [""]),
            InferenceGenerateRequest(prompt: "hi", maxTokens: 4, stop: [String(repeating: "s", count: 65)]),
            InferenceGenerateRequest(prompt: "hi", maxTokens: 4, grammar: ""),
            InferenceGenerateRequest(prompt: "hi", maxTokens: 4, grammar: String(repeating: "g", count: 64 * 1024 + 1)),
        ]
        for request in cases {
            guard case .invalidParameter? = error(try await generate(handler, request)) else {
                Issue.record("accepted \(request.temperature) \(request.stop.count) \(request.grammar?.count ?? -1)")
                continue
            }
        }
    }

    @Test func requiresALoadedModel() async throws {
        let handler = InferenceServiceHandler(engine: StubEngine(), exitProcess: {})
        #expect(error(try await generate(handler, InferenceGenerateRequest(prompt: "hi", maxTokens: 4))) == .modelNotLoaded)
        let count = InferenceCodec.encode(InferenceTokenCountRequest(text: "hi"))
        #expect(error(try await reply(Int.self) { handler.tokenCount(count, reply: $0) }) == .modelNotLoaded)
    }

    @Test func oneGenerationAtATimeAndCancelStopsIt() async throws {
        let (handler, engine) = try await loaded()
        engine.holdGeneration = true
        let body = InferenceCodec.encode(InferenceGenerateRequest(prompt: "hi", maxTokens: 4))
        let first = Task { try await reply(InferenceGenerateResult.self) { handler.generate(body, reply: $0) } }
        #expect(await eventually { engine.isGenerating })
        #expect(error(try await generate(handler, InferenceGenerateRequest(prompt: "again", maxTokens: 4))) == .busy)
        // A token count does not queue behind the generation either.
        let count = InferenceCodec.encode(InferenceTokenCountRequest(text: "hi"))
        #expect(error(try await reply(Int.self) { handler.tokenCount(count, reply: $0) }) == .busy)

        _ = try await reply(InferenceEmpty.self) { handler.cancelGeneration(reply: $0) }
        guard case .success(let result) = try await first.value else { Issue.record("cancelled run failed"); return }
        #expect(result.stopReason == .cancelled)
        engine.holdGeneration = false
        // Not busy any more, and the stale cancel does not leak into the next run.
        guard case .success(let next) = try await generate(handler, InferenceGenerateRequest(prompt: "hi", maxTokens: 4)) else {
            Issue.record("second run failed"); return
        }
        #expect(next.stopReason == .endOfText)
    }

    @Test func refusesBadModelHandles() async throws {
        let handler = InferenceServiceHandler(engine: StubEngine(), exitProcess: {})
        let params = InferenceCodec.encode(InferenceLoadParams())
        func load(_ handle: FileHandle) async throws -> InferenceError? {
            error(try await reply(InferenceModelInfo.self) { handler.loadModel(handle, params: params, reply: $0) })
        }
        // A character device, a directory, a non-GGUF file, a file too short, and a writable handle.
        let devNull = try #require(FileHandle(forReadingAtPath: "/dev/null"))
        #expect(try await load(devNull) == .badModelHandle("not a regular file"))
        // FileHandle(forReadingAtPath:) does not open directories, so take the descriptor with open(2).
        let dirFD = open(NSTemporaryDirectory(), O_RDONLY | O_DIRECTORY)
        try #require(dirFD >= 0)
        let dir = FileHandle(fileDescriptor: dirFD, closeOnDealloc: true)
        #expect(try await load(dir) == .badModelHandle("not a regular file"))
        let (notGGUF, url1) = try makeFakeGGUF(contents: Data(repeating: 0x41, count: 64))
        defer { try? FileManager.default.removeItem(at: url1) }
        #expect(try await load(notGGUF) == .badModelHandle("not a GGUF file"))
        let (short, url2) = try makeFakeGGUF(contents: Data("GGUF".utf8))
        defer { try? FileManager.default.removeItem(at: url2) }
        #expect(try await load(short) == .badModelHandle("file too small for a GGUF model"))
        let (_, url3) = try makeFakeGGUF()
        defer { try? FileManager.default.removeItem(at: url3) }
        let writable = try FileHandle(forUpdating: url3)
        #expect(try await load(writable) == .badModelHandle("the handle must be read-only"))
        #expect(throws: InferenceError.badModelHandle("no file descriptor")) {
            try InferenceWeightsCheck.validate(fileDescriptor: -1)
        }
        // Bad load parameters.
        let (good, url4) = try makeFakeGGUF()
        defer { try? FileManager.default.removeItem(at: url4) }
        for bad in [InferenceLoadParams(contextLength: 16), InferenceLoadParams(contextLength: 1 << 20),
                    InferenceLoadParams(gpuLayers: -2)] {
            let body = InferenceCodec.encode(bad)
            let outcome = try await reply(InferenceModelInfo.self) { handler.loadModel(good, params: body, reply: $0) }
            guard case .invalidParameter? = error(outcome) else { Issue.record("accepted \(bad)"); continue }
        }
    }

    @Test func unloadFreesTheModelAndEndsTheProcessUnlessNewWorkArrives() async throws {
        let engine = StubEngine()
        let exits = InferenceCounter()
        let handler = InferenceServiceHandler(engine: engine, unloadExitDelay: .milliseconds(30),
                                              exitProcess: { exits.increment() })
        _ = try await reply(InferenceEmpty.self) { handler.unload(reply: $0) }
        #expect(engine.unloads == 1)
        #expect(await eventually { exits.value == 1 })

        // A request after unload (a new connection) keeps the process alive.
        let other = InferenceServiceHandler(engine: StubEngine(), unloadExitDelay: .milliseconds(100),
                                            exitProcess: { exits.increment() })
        _ = try await reply(InferenceEmpty.self) { other.unload(reply: $0) }
        let count = InferenceCodec.encode(InferenceTokenCountRequest(text: "hi"))
        _ = try await reply(Int.self) { other.tokenCount(count, reply: $0) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(exits.value == 1)
    }

    @Test func refusesAModelOverTheSizeCap() throws {
        var limits = InferenceLimits.service
        limits.maxModelBytes = 63
        let (handle, url) = try makeFakeGGUF()                     // 64 bytes
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: InferenceError.badModelHandle("model file too large")) {
            try InferenceWeightsCheck.validate(fileDescriptor: handle.fileDescriptor, limits: limits)
        }
        #expect(InferenceLimits.service.maxModelBytes == 8 * 1024 * 1024 * 1024)
    }

    @Test func grammarNestingDepthIgnoresLiteralsClassesAndComments() throws {
        #expect(InferenceGrammarCheck.nestingDepth(of: #"root ::= "a""#) == 0)
        #expect(InferenceGrammarCheck.nestingDepth(of: #"root ::= ("a" ("b" | "c"))*"#) == 2)
        #expect(InferenceGrammarCheck.nestingDepth(of: #"root ::= "((((" [(((] "\"(""#) == 0)
        #expect(InferenceGrammarCheck.nestingDepth(of: "# (((( comment\nroot ::= (\"x\")") == 1)
        let ok = "root ::= " + String(repeating: "(", count: 64) + "\"a\"" + String(repeating: ")", count: 64)
        #expect(throws: Never.self) { try InferenceGenerateRequest(prompt: "p", maxTokens: 1, grammar: ok).validate() }
        let deep = "root ::= " + String(repeating: "(", count: 65) + "\"a\"" + String(repeating: ")", count: 65)
        #expect(throws: InferenceError.invalidParameter("grammar nests groups deeper than 64 levels")) {
            try InferenceGenerateRequest(prompt: "p", maxTokens: 1, grammar: deep).validate()
        }
    }

    @Test func trimsAnIncompleteUTF8Tail() {
        let euro = Array("€".utf8)                                   // E2 82 AC
        #expect(InferenceUTF8.trimIncompleteTail(Array("ab".utf8) + euro) == Array("ab".utf8) + euro)
        #expect(InferenceUTF8.trimIncompleteTail(Array("ab".utf8) + euro.prefix(2)) == Array("ab".utf8))
        #expect(InferenceUTF8.trimIncompleteTail(Array("ab".utf8) + euro.prefix(1)) == Array("ab".utf8))
        let emoji = Array("🙂".utf8)                                 // 4 bytes
        #expect(InferenceUTF8.trimIncompleteTail(emoji.dropLast().map { $0 }) == [])
        #expect(InferenceUTF8.trimIncompleteTail(emoji) == emoji)
        #expect(InferenceUTF8.trimIncompleteTail([]) == [])
        #expect(InferenceUTF8.trimIncompleteTail(Array("plain".utf8)) == Array("plain".utf8))
    }

    @Test func lifetimeExitsAfterTheGraceDelayOnlyWhenNoConnectionIsLeft() async {
        let exits = InferenceCounter()
        let lifetime = InferenceServiceLifetime(graceDelay: .milliseconds(100), exitProcess: { exits.increment() })
        lifetime.connectionOpened()
        lifetime.connectionOpened()
        lifetime.connectionClosed()                                  // one left: no exit
        try? await Task.sleep(for: .milliseconds(250))
        #expect(exits.value == 0)

        lifetime.connectionClosed()                                  // none left: exit after the grace delay
        #expect(exits.value == 0)
        #expect(await eventually { exits.value == 1 })

        // A connection that opens during the grace delay keeps the process alive.
        let other = InferenceCounter()
        let busy = InferenceServiceLifetime(graceDelay: .milliseconds(150), exitProcess: { other.increment() })
        busy.connectionOpened()
        busy.connectionClosed()
        busy.connectionOpened()                                      // a call right after an idle unload
        try? await Task.sleep(for: .milliseconds(400))
        #expect(other.value == 0)
        #expect(busy.openConnections == 1)
        // Close, reopen, close: the first pending exit is void, the second one fires, once.
        busy.connectionClosed()
        busy.connectionOpened()
        busy.connectionClosed()
        #expect(await eventually { other.value == 1 })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(other.value == 1)
    }

    @Test func stopMatcherFindsStopsAcrossPieces() {
        let out = Array("hello\nworld".utf8)
        #expect(InferenceStopMatcher.firstStop(in: out, from: 0, stops: [Array("\n".utf8)]) == 5)
        #expect(InferenceStopMatcher.firstStop(in: out, from: 3, stops: [Array("lo\nw".utf8)]) == 3)
        #expect(InferenceStopMatcher.firstStop(in: out, from: 0, stops: [Array("xyz".utf8)]) == nil)
        #expect(InferenceStopMatcher.firstStop(in: out, from: 0, stops: []) == nil)
        #expect(InferenceStopMatcher.firstStop(in: out, from: -4, stops: [Array("h".utf8)]) == 0)
        // Earliest of several stops wins.
        #expect(InferenceStopMatcher.firstStop(in: out, from: 0, stops: [Array("world".utf8), Array("llo".utf8)]) == 2)
    }

    @Test func messagesRoundTripThroughJSON() throws {
        let request = InferenceGenerateRequest(prompt: "p", maxTokens: 3, grammar: "root ::= \"a\"", temperature: 0.7,
                                               stop: ["\n"], seed: 42)
        let decoded = try InferenceCodec.decode(InferenceGenerateRequest.self, from: InferenceCodec.encode(request), limit: 1 << 20)
        #expect(decoded == request)
        let failure = InferenceCodec.encode(InferenceOutcome<Int>.failure(.promptTooLong(tokens: nil, limit: 5)))
        guard case .failure(let error) = try InferenceCodec.decode(InferenceOutcome<Int>.self, from: failure, limit: 1 << 20) else {
            Issue.record("expected failure"); return
        }
        #expect(error == .promptTooLong(tokens: nil, limit: 5))
    }
}
