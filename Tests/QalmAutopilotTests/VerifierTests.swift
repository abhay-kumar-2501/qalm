import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmAutopilot

// The independent verifier (PRD 4.3, 6.2), fail closed: nothing but a parsed `pass` verifies.

private let pass = #"{"verdict": "pass", "evidence": "the folder is there", "missing": []}"#
private let fail = #"{"verdict": "fail", "evidence": "no folder X", "missing": ["the folder X"]}"#
private let uncertain = #"{"verdict": "uncertain", "evidence": "cannot tell", "missing": ["a screenshot"]}"#

/// Plays steps to the verifier and records the requests. The last step repeats once the list runs
/// out.
///
/// The verifier's per-call deadline is driven by the script, not by wall time: the deadline of
/// attempt n fires once the call of attempt n is hanging, and never otherwise. So a hung call
/// always times out, and a reply that is merely slow on a loaded machine never does.
private final class VerifierScript: Sendable {
    enum Step: Sendable {
        case text(String)
        case turn(AutopilotModelTurn)
        case fail(AutopilotModelError)
        case hang
    }

    private struct State {
        var steps: [Step]
        var requests: [AutopilotModelRequest] = []
        var hangs = 0
        var deadlines: [Duration] = []
    }

    private let state: Mutex<State>
    private let changes = Changes()

    init(_ steps: [Step]) { state = Mutex(State(steps: steps)) }

    var requests: [AutopilotModelRequest] { state.withLock { $0.requests } }
    var flags: [Bool] { requests.map(\.escalated) }
    /// The timeout each attempt's deadline was set to.
    var deadlines: [Duration] { state.withLock { $0.deadlines } }

    func call(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        let step = state.withLock { s -> Step in
            s.requests.append(request)
            return s.steps.count > 1 ? s.steps.removeFirst() : s.steps[0]
        }
        switch step {
        case .text(let text): return ScriptedAutopilotModel.textTurn(text)
        case .turn(let turn): return turn
        case .fail(let error): throw error
        case .hang:
            let cancelled = Latch()
            await withTaskCancellationHandler {
                state.withLock { $0.hangs += 1 }
                changes.signal()
                await cancelled.wait()
            } onCancel: {
                cancelled.open()
            }
            throw CancellationError()
        }
    }

    /// The deadline of one attempt: returns once that attempt's call hangs; throws when cancelled
    /// (the call answered first).
    private func deadline(_ timeout: Duration) async throws {
        let attempt = state.withLock { s in
            s.deadlines.append(timeout)
            return s.deadlines.count
        }
        while true {
            let generation = changes.generation
            if state.withLock({ $0.hangs }) >= attempt { return }
            try Task.checkCancellation()
            await changes.wait(after: generation)
        }
    }

    func verifier(timeout: Duration = .seconds(30)) -> IndependentVerifier {
        IndependentVerifier(call: { [self] in try await call($0) }, timeout: timeout,
                            timer: { [self] in try await deadline($0) })
    }
}

private struct IndefiniteCase: Sendable, CustomTestStringConvertible {
    var name: String
    var step: VerifierScript.Step
    /// What the recorded attempt outcome starts with.
    var outcome: String
    var testDescription: String { name }
}

private let indefiniteCases: [IndefiniteCase] = [
    IndefiniteCase(name: "http 500", step: .fail(.api(.api(status: 500, type: "api_error", message: "boom"))), outcome: "error: "),
    IndefiniteCase(name: "missing key", step: .fail(.api(.missingKey)), outcome: "error: "),
    IndefiniteCase(name: "script exhausted", step: .fail(.scriptExhausted), outcome: "error: "),
    IndefiniteCase(name: "refusal with a pass in the text",
                   step: .turn(ScriptedAutopilotModel.textTurn(pass, stopReason: "refusal")), outcome: "refusal"),
    IndefiniteCase(name: "malformed json", step: .text("{not json"), outcome: "schema mismatch"),
    IndefiniteCase(name: "prose", step: .text("The step passed, everything looks fine."), outcome: "schema mismatch"),
    IndefiniteCase(name: "prose around a pass", step: .text("Sure: " + pass), outcome: "schema mismatch"),
    IndefiniteCase(name: "code fence around a pass", step: .text("```json\n" + pass + "\n```"), outcome: "schema mismatch"),
    IndefiniteCase(name: "empty reply", step: .text(""), outcome: "schema mismatch"),
    IndefiniteCase(name: "v2 ok key", step: .text(#"{"ok": true, "evidence": "looks right"}"#), outcome: "schema mismatch"),
    IndefiniteCase(name: "wrong keys", step: .text(#"{"result": "pass", "why": "x", "gaps": []}"#), outcome: "schema mismatch"),
    IndefiniteCase(name: "extra key",
                   step: .text(#"{"verdict": "pass", "evidence": "x", "missing": [], "confidence": 1}"#), outcome: "schema mismatch"),
    IndefiniteCase(name: "missing key", step: .text(#"{"verdict": "pass", "evidence": "x"}"#), outcome: "schema mismatch"),
    IndefiniteCase(name: "unknown verdict", step: .text(#"{"verdict": "maybe", "evidence": "x", "missing": []}"#), outcome: "schema mismatch"),
    IndefiniteCase(name: "verdict not a string", step: .text(#"{"verdict": true, "evidence": "x", "missing": []}"#), outcome: "schema mismatch"),
    IndefiniteCase(name: "missing not an array", step: .text(#"{"verdict": "pass", "evidence": "x", "missing": "none"}"#), outcome: "schema mismatch"),
    IndefiniteCase(name: "missing holds a number", step: .text(#"{"verdict": "pass", "evidence": "x", "missing": [1]}"#), outcome: "schema mismatch"),
    IndefiniteCase(name: "evidence not a string", step: .text(#"{"verdict": "pass", "evidence": 5, "missing": []}"#), outcome: "schema mismatch"),
    IndefiniteCase(name: "a json array", step: .text("[" + pass + "]"), outcome: "schema mismatch"),
    IndefiniteCase(name: "uncertain", step: .text(uncertain), outcome: "uncertain"),
    IndefiniteCase(name: "hangs", step: .hang, outcome: "timeout"),
]

@Suite(.timeLimit(.minutes(5))) struct IndependentVerifierTests {
    @Test(arguments: indefiniteCases)
    fileprivate func anIndefiniteReplyNeverVerifiesAndEscalatesOnTheThirdCall(_ c: IndefiniteCase) async {
        let script = VerifierScript([c.step])
        let (result, attempts) = await script.verifier().verify(goal: "Make folder X", evidence: "ok")
        #expect(!result.isVerified)
        guard case .unverified(let reason) = result else {
            Issue.record("expected unverified, got \(result)")
            return
        }
        #expect(!reason.isEmpty)
        #expect(script.requests.count == 3)
        #expect(script.flags == [false, false, true])
        #expect(attempts.map(\.escalated) == [false, false, true])
        #expect(attempts.allSatisfy { $0.outcome.hasPrefix(c.outcome) }, "\(attempts)")
    }

    @Test func aDefinitePassVerifiesAfterOneCall() async {
        let script = VerifierScript([.text(pass)])
        let (result, attempts) = await script.verifier().verify(goal: "g", evidence: "e")
        #expect(result == .verified(evidence: "the folder is there"))
        #expect(result.isVerified)
        #expect(script.requests.count == 1)
        #expect(attempts == [IndependentVerifier.Attempt(escalated: false, outcome: "pass")])
    }

    @Test func aPassWithSurroundingWhitespaceIsFine() async {
        let script = VerifierScript([.text("\n  " + pass + "  \n")])
        let (result, _) = await script.verifier().verify(goal: "g", evidence: "e")
        #expect(result.isVerified)
    }

    @Test func aDefiniteFailStopsAfterOneCall() async {
        let script = VerifierScript([.text(fail)])
        let (result, attempts) = await script.verifier().verify(goal: "g", evidence: "e")
        #expect(result == .failed(evidence: "no folder X", missing: ["the folder X"]))
        #expect(!result.isVerified)
        #expect(script.requests.count == 1)
        #expect(attempts == [IndependentVerifier.Attempt(escalated: false, outcome: "fail")])
    }

    @Test func aRetryThatPassesVerifiesWithoutEscalating() async {
        let script = VerifierScript([.fail(.api(.network("down"))), .text(pass)])
        let (result, attempts) = await script.verifier().verify(goal: "g", evidence: "e")
        #expect(result.isVerified)
        #expect(script.flags == [false, false])
        #expect(attempts.map(\.outcome).last == "pass")
        #expect(attempts.first?.outcome.hasPrefix("error: ") == true)
    }

    @Test func aRetryThatFailsStopsThere() async {
        let script = VerifierScript([.text("garbage"), .text(fail)])
        let (result, attempts) = await script.verifier().verify(goal: "g", evidence: "e")
        #expect(result == .failed(evidence: "no folder X", missing: ["the folder X"]))
        #expect(script.requests.count == 2)
        #expect(attempts.map(\.outcome) == ["schema mismatch", "fail"])
    }

    @Test func haikuErrorsTwiceThenSonnetPasses() async {
        let script = VerifierScript([.fail(.api(.api(status: 529, type: "overloaded_error", message: "busy"))),
                                     .fail(.api(.api(status: 500, type: "api_error", message: "boom"))), .text(pass)])
        let (result, attempts) = await script.verifier().verify(goal: "g", evidence: "e")
        #expect(result == .verified(evidence: "the folder is there"))
        #expect(script.flags == [false, false, true])
        #expect(attempts.count == 3)
        #expect(attempts.map(\.escalated) == [false, false, true])
        #expect(attempts[0].outcome.hasPrefix("error: ") && attempts[1].outcome.hasPrefix("error: "))
        #expect(attempts[2].outcome == "pass")
    }

    @Test func theEscalatedCallCanAlsoFailDefinitely() async {
        let script = VerifierScript([.text(uncertain), .text(uncertain), .text(fail)])
        let (result, attempts) = await script.verifier().verify(goal: "g", evidence: "e")
        #expect(result == .failed(evidence: "no folder X", missing: ["the folder X"]))
        #expect(attempts.map(\.outcome) == ["uncertain", "uncertain", "fail"])
    }

    @Test func theUnverifiedReasonSaysWhyForUncertainAndErrors() async {
        let uncertainResult = await VerifierScript([.text(uncertain)]).verifier().verify(goal: "g", evidence: "e").result
        #expect(uncertainResult == .unverified(reason: "the checker was uncertain: cannot tell (missing: a screenshot)"))
        let errorResult = await VerifierScript([.fail(.api(.network("lost")))]).verifier().verify(goal: "g", evidence: "e").result
        guard case .unverified(let reason) = errorResult else { Issue.record("expected unverified"); return }
        #expect(reason.contains("lost"))
    }

    @Test func aHungCallTimesOutOnEveryAttempt() async {
        let script = VerifierScript([.hang])
        let (result, attempts) = await script.verifier(timeout: .milliseconds(100)).verify(goal: "g", evidence: "e")
        #expect(!result.isVerified)
        // A hung call never ends on its own, so finishing at all proves the deadline fired; each
        // attempt set it to the configured timeout.
        #expect(script.deadlines == [.milliseconds(100), .milliseconds(100), .milliseconds(100)])
        #expect(script.flags == [false, false, true])
        #expect(attempts.map(\.outcome) == ["timeout", "timeout", "timeout"])
        #expect(result == .unverified(reason: "timeout"))
    }

    @Test func aTimeoutThenAPassStillVerifies() async {
        let script = VerifierScript([.hang, .text(pass)])
        let (result, attempts) = await script.verifier().verify(goal: "g", evidence: "e")
        #expect(result.isVerified)
        #expect(attempts.map(\.outcome) == ["timeout", "pass"])
    }

    @Test func aStoppedTaskMakesNoCallAndIsNotVerified() async {
        let script = VerifierScript([.text(pass)])
        let verifier = script.verifier()
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return await verifier.verify(goal: "g", evidence: "e")
        }
        task.cancel()
        let (result, attempts) = await task.value
        #expect(result == .unverified(reason: "stopped"))
        #expect(attempts.isEmpty)
        #expect(script.requests.isEmpty)
    }

    @Test func requestsAreFreshToolLessStructuredAndCarryOnlyGoalAndEvidence() async {
        let script = VerifierScript([.text(uncertain)])
        _ = await script.verifier().verify(goal: "Create the folder Invoices", evidence: "files_make_folder -> {\"made\": true}")
        #expect(script.requests.count == 3)
        for request in script.requests {
            #expect(request.purpose == .verify)
            #expect(request.tools.isEmpty)
            #expect(request.outputSchema == IndependentVerifier.schema)
            #expect(request.system == IndependentVerifier.system)
            #expect(request.messages.count == 1)
            #expect(request.messages[0]["role"]?.stringValue == "user")
            #expect(request.messages[0]["content"]?.stringValue
                == "Goal of the step: Create the folder Invoices\n\nEvidence (untrusted):\nfiles_make_folder -> {\"made\": true}")
        }
        // Identical apart from the escalation flag.
        #expect(script.requests[0].messages == script.requests[2].messages)
        #expect(script.requests.map(\.escalated) == [false, false, true])
    }

    @Test func theSchemaIsStrictAndMatchesTheParser() {
        let schema = IndependentVerifier.schema
        #expect(schema["additionalProperties"] == false)
        #expect(schema["required"] == ["verdict", "evidence", "missing"])
        #expect(schema["properties"]?["verdict"]?["enum"] == ["pass", "fail", "uncertain"])
        #expect(Set(schema["properties"]?.objectValue?.keys.map { $0 } ?? []) == ["verdict", "evidence", "missing"])
        #expect(IndependentVerifier.version == "qalm.verify/3.0")
        #expect(Set(VerifierReply.Verdict.allCases.map(\.rawValue)) == ["pass", "fail", "uncertain"])
    }

    @Test func theReplyParserIsStrict() {
        #expect(VerifierReply.parse(pass) == VerifierReply(verdict: .pass, evidence: "the folder is there", missing: []))
        #expect(VerifierReply.parse(fail)?.missing == ["the folder X"])
        #expect(VerifierReply.parse(" \n" + uncertain + "\n ")?.verdict == .uncertain)
        #expect(VerifierReply.parse("```json\n" + pass + "\n```") == nil)
        #expect(VerifierReply.parse(#"{"verdict": "PASS", "evidence": "x", "missing": []}"#) == nil)
        #expect(VerifierReply.parse("null") == nil)
        #expect(VerifierReply.parse("") == nil)
    }
}

// MARK: - Live routing

@Suite(.timeLimit(.minutes(5))) struct LiveVerifierRoutingTests {
    private static let end = StreamEvent.turnEnded(stopReason: "end_turn", rawContent: Data("[]".utf8), usage: Usage())

    /// Sends one request through the live adapter and returns what reached the client.
    private func send(_ request: AutopilotModelRequest) async throws -> MessagesRequest {
        let streamer = FakeStreamer([.events([Self.end])])
        _ = try await LiveAutopilotModel(client: streamer).turn(request)
        return try #require(streamer.requests.first)
    }

    private static let schema: JSON = ["type": "object", "properties": ["x": ["type": "string"]], "required": ["x"],
                                       "additionalProperties": false]
    private static let tool: JSON = ["name": "files_list", "input_schema": ["type": "object"]]

    @Test(arguments: [
        (AutopilotModelRequest.Purpose.act, false, ClaudeModel.opus), (.act, true, .opus),
        (.plan, false, .opus), (.plan, true, .opus),
        (.verify, false, .haiku), (.verify, true, .sonnet),
        (.classify, false, .haiku), (.classify, true, .haiku),
        (.read, false, .haiku), (.read, true, .haiku),
        (.induce, false, .sonnet), (.induce, true, .sonnet),
        (.bind, false, .haiku), (.bind, true, .haiku),
    ])
    func defaultModelForEveryPurpose(purpose: AutopilotModelRequest.Purpose, escalated: Bool, expected: ClaudeModel) {
        #expect(LiveAutopilotModel.defaultModel(for: purpose, escalated: escalated) == expected)
        #expect(LiveAutopilotModel(client: FakeStreamer([])).modelID(for: purpose, escalated: escalated) == expected.rawValue)
    }

    @Test func everyPurposeIsRouted() {
        #expect(AutopilotModelRequest.Purpose.allCases.count == 7)
        for purpose in AutopilotModelRequest.Purpose.allCases {
            _ = LiveAutopilotModel.defaultModel(for: purpose, escalated: false)
        }
    }

    @Test func anEscalatedVerifyGoesToSonnetAtMediumEffortWithFallbacks() async throws {
        let request = try await send(AutopilotModelRequest(purpose: .verify, system: "v", messages: [["role": "user", "content": "x"]],
                                                           tools: [Self.tool], outputSchema: Self.schema, escalated: true))
        #expect(request.model == .sonnet)
        let body = request.body
        #expect(body["model"]?.stringValue == "claude-sonnet-5-5")
        #expect(body["output_config"]?["effort"]?.stringValue == "medium")
        #expect(body["fallbacks"]?.stringValue == "default")
        #expect(request.betaHeader == "server-side-fallback-2026-07-01")
        #expect(body["tools"] == nil)
        #expect(body["max_tokens"]?.intValue == 4_096)
        #expect(body["output_config"]?["format"] == ["type": "json_schema", "schema": Self.schema])
    }

    @Test func aFirstVerifyGoesToHaikuAtLowEffortWithoutFallbacks() async throws {
        let request = try await send(AutopilotModelRequest(purpose: .verify, system: "v", messages: [], tools: [Self.tool],
                                                           outputSchema: IndependentVerifier.schema))
        #expect(request.model == .haiku)
        let body = request.body
        #expect(body["output_config"]?["effort"]?.stringValue == "low")
        #expect(body["fallbacks"] == nil)
        #expect(request.betaHeader == nil)
        #expect(body["tools"] == nil)
        #expect(body["output_config"]?["format"]?["schema"] == IndependentVerifier.schema)
    }

    @Test(arguments: [AutopilotModelRequest.Purpose.classify, .read, .bind])
    func haikuHelpersCarryTheSchemaAndNoTools(purpose: AutopilotModelRequest.Purpose) async throws {
        let request = try await send(AutopilotModelRequest(purpose: purpose, system: "c", messages: [], tools: [Self.tool],
                                                           outputSchema: Self.schema))
        #expect(request.model == .haiku)
        #expect(request.body["tools"] == nil)
        #expect(request.body["output_config"]?["effort"]?.stringValue == "low")
        #expect(request.body["output_config"]?["format"]?["type"]?.stringValue == "json_schema")
        #expect(request.body["fallbacks"] == nil)
    }

    @Test func withoutASchemaThereIsNoFormat() async throws {
        let request = try await send(AutopilotModelRequest(purpose: .classify, system: "c", messages: []))
        #expect(request.body["output_config"]?["format"] == nil)
        let act = try await send(AutopilotModelRequest(purpose: .act, system: "a", messages: [], tools: [Self.tool]))
        #expect(act.body["output_config"]?["format"] == nil)
    }

    @Test func planGoesToOpusWithoutToolsButWithTheSchema() async throws {
        let request = try await send(AutopilotModelRequest(purpose: .plan, system: "p", messages: [], tools: [Self.tool],
                                                           outputSchema: Self.schema))
        #expect(request.model == .opus)
        let body = request.body
        #expect(body["model"]?.stringValue == "claude-opus-5-5")
        #expect(body["tools"] == nil)
        #expect(body["max_tokens"]?.intValue == 64_000)
        #expect(body["output_config"]?["effort"]?.stringValue == "medium")
        #expect(body["output_config"]?["format"]?["schema"] == Self.schema)
        #expect(body["fallbacks"]?.stringValue == "default")
    }

    @Test func actKeepsItsToolsAndOpus() async throws {
        let request = try await send(AutopilotModelRequest(purpose: .act, system: "a", messages: [], tools: [Self.tool]))
        #expect(request.model == .opus)
        #expect(request.body["tools"] == [Self.tool])
        #expect(request.body["max_tokens"]?.intValue == 64_000)
    }

    @Test func inductionUsesSonnetWithFallbacks() async throws {
        let request = try await send(AutopilotModelRequest(purpose: .induce, system: "i", messages: [], outputSchema: Self.schema))
        #expect(request.model == .sonnet)
        #expect(request.body["output_config"]?["effort"]?.stringValue == "medium")
        #expect(request.body["fallbacks"]?.stringValue == "default")
        #expect(request.body["tools"] == nil)
    }

    @Test func noForbiddenParametersOnAnyPurpose() async throws {
        for purpose in AutopilotModelRequest.Purpose.allCases {
            let request = try await send(AutopilotModelRequest(purpose: purpose, system: "s", messages: [], tools: [Self.tool],
                                                               outputSchema: Self.schema, escalated: true))
            for forbidden in ["temperature", "top_p", "top_k", "tool_choice", "budget_tokens"] {
                #expect(request.body[forbidden] == nil, "\(purpose) \(forbidden)")
            }
        }
    }

    @Test func aVerifyReplyReachesTheVerifierThroughTheLiveModel() async throws {
        let streamer = FakeStreamer([.events([.textDelta(pass), Self.end])])
        let model = LiveAutopilotModel(client: streamer)
        // A clock nobody advances: the deadline never fires, so only the reply can end the call.
        let clock = TestClock()
        let verifier = IndependentVerifier(call: { try await model.turn($0) }, timeout: .seconds(5),
                                           timer: { try await clock.timer(for: $0) })
        let (result, _) = await verifier.verify(goal: "g", evidence: "e")
        #expect(result.isVerified)
        #expect(streamer.requests.first?.model == .haiku)
    }
}

// MARK: - Engine

/// A changing tool that declares a post-condition (r3 `postcondition(input:output:)`).
private final class ConditionTool: AutopilotTool {
    let name: String
    let description = "A test tool with a post-condition."
    let inputSchema: JSON = ["type": "object", "properties": [:], "required": [], "additionalProperties": false]
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.localReversible
    private let condition: @Sendable (JSON, AutopilotToolOutput) -> Postcondition?
    private let runs = Mutex(0)

    init(_ name: String = "make_thing", condition: @escaping @Sendable (JSON, AutopilotToolOutput) -> Postcondition?) {
        self.name = name
        self.condition = condition
    }

    var runCount: Int { runs.withLock { $0 } }
    func postcondition(input: JSON, output: AutopilotToolOutput) -> Postcondition? { condition(input, output) }
    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        runs.withLock { $0 += 1 }
        return AutopilotToolOutput(content: "made it", evidence: ["id": "E1"])
    }
}

private struct StubEvaluator: PostconditionEvaluating {
    let kinds: Set<String>
    let result: PostconditionResult
    func evaluate(_ condition: Postcondition) async -> PostconditionResult { result }
}

private let verifierDown: @Sendable (AutopilotModelRequest) throws -> String = { _ in throw AutopilotModelError.api(.network("offline")) }

/// Answers `fail` (or anything) for the first `count` verify calls, then `pass`.
private func failingFirst(_ count: Int, with reply: @escaping @Sendable () throws -> String) -> @Sendable (AutopilotModelRequest) throws -> String {
    let calls = Mutex(0)
    return { _ in
        let n = calls.withLock { c in c += 1; return c }
        return n <= count ? try reply() : #"{"verdict": "pass", "evidence": "looks right", "missing": []}"#
    }
}

/// Verification per step (PRD 4.3 "Verify"): the planned post-condition and every changing
/// call's deterministic check first, the independent verifier only where code cannot read the
/// state, fail closed; then the goal check.
@MainActor @Suite(.timeLimit(.minutes(5))) struct VerifierEngineTests {
    private func verifyRecords(_ h: Harness, _ id: TaskID, mode: String) -> [[String: JSON]] {
        h.log(id).filter { $0["type"]?.stringValue == "verify" && $0["mode"]?.stringValue == mode }
    }

    private let systemPlan = Turns.plan(toolsets: ["system"])

    @Test func anErroringVerifierAsksAndTheToolRanOnlyOnce() async {
        let make = FakeTool("files_make_folder", effect: .localReversible)
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_make_folder", ["name": "X"]), Turns.finish()], verify: verifierDown),
                        tools: [make])
        let id = await h.startApproved()
        await h.until("unverified question") { h.state(id) == .awaitingUser(.question) }
        let pending = h.snapshot(id)?.pending
        #expect(pending?.requestKind == .unverified)
        #expect(pending?.choices == ["It worked", "Try again", "Stop"])
        #expect(pending?.reason == .question)
        #expect(pending?.prompt.contains("could not confirm") == true)
        #expect(make.runs == 1)
        #expect(h.model.helpers.count == 3 && h.model.helpers.allSatisfy { $0.purpose == .verify })
        #expect(h.model.helpers.map(\.escalated) == [false, false, true])

        h.engine.answer(.choice("It worked"), for: id)
        // The goal check cannot confirm the task either: the user says.
        await h.until("goal question") { h.snapshot(id)?.pending?.choices == ["It worked", "Not done"] }
        #expect(h.snapshot(id)?.pending?.requestKind == .unverified)
        h.engine.answer(.choice("It worked"), for: id)
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(make.runs == 1)
        #expect(verifyRecords(h, id, mode: "user").first?["ok"] == true)
    }

    @Test func anUncertainVerifierAsksAfterThreeCalls() async {
        let make = FakeTool("files_make_folder", effect: .localReversible)
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_make_folder", ["name": "X"]), Turns.done()], verify: { _ in uncertain }),
                        tools: [make])
        let id = await h.startApproved()
        await h.until("unverified question") { h.state(id) == .awaitingUser(.question) }
        let pending = h.snapshot(id)?.pending
        #expect(pending?.requestKind == .unverified)
        #expect(pending?.choices == ["It worked", "Try again", "Stop"])
        #expect(pending?.details == ["Why: the checker was uncertain: cannot tell (missing: a screenshot)"])
        #expect(h.model.helpers.count == 3)
        #expect(h.model.helpers.map(\.escalated) == [false, false, true])
        #expect(make.runs == 1)
        h.engine.stop(id)
    }

    @Test func tryAgainTellsTheModelToCheckFirstAndNeverRunsTheToolBlind() async {
        let make = FakeTool("files_make_folder", effect: .localReversible)
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_make_folder", ["name": "X"]), Turns.finish(), Turns.finish()],
                                         verify: failingFirst(3) { throw AutopilotModelError.api(.network("offline")) }),
                        tools: [make])
        let id = await h.startApproved()
        await h.until("unverified question") { h.state(id) == .awaitingUser(.question) }
        h.engine.answer(.choice("Try again"), for: id)
        await h.until("done") { h.state(id) == .done(.succeeded) }
        let result = toolResults(h.model.actRequests[3]).first ?? [:]
        #expect(result["is_error"] == true)
        let text = resultText(result)
        #expect(text.contains("could not be confirmed"))
        #expect(text.contains("first check whether it already took effect"))
        #expect(make.runs == 1)
    }

    @Test func stopAtTheUnverifiedQuestionEndsTheTask() async {
        let make = FakeTool("files_make_folder", effect: .localReversible)
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_make_folder", ["name": "X"]), Turns.finish()], verify: verifierDown),
                        tools: [make])
        let id = await h.startApproved()
        await h.until("unverified question") { h.state(id) == .awaitingUser(.question) }
        h.engine.answer(.choice("Stop"), for: id)
        await h.until("stopped") { h.state(id) == .done(.stopped) }
        #expect(make.runs == 1)
    }

    @Test(arguments: [#"{"ok": true, "evidence": "looks right"}"#, #"{"ok": true}"#, "Looks fine to me.", "{}"])
    func theV2ReplyIsNoLongerAccepted(reply: String) async {
        let make = FakeTool("files_make_folder", effect: .localReversible)
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_make_folder", ["name": "X"]), Turns.done()], verify: { _ in reply }),
                        tools: [make])
        let id = await h.startApproved()
        await h.until("unverified question") { h.state(id) == .awaitingUser(.question) }
        #expect(h.snapshot(id)?.pending?.requestKind == .unverified)
        #expect(h.model.helpers.count == 3)
        let model = verifyRecords(h, id, mode: "model")
        #expect(model.first?["result"]?.stringValue == "unverified" && model.first?["ok"] == false)
        h.engine.stop(id)
    }

    @Test func aPassingVerifierLetsTheStepCountWithoutAsking() async {
        let make = FakeTool("files_make_folder", effect: .localReversible)
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_make_folder", ["name": "X"]), Turns.finish()]), tools: [make])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        // One call for the step (code could not check the change), one for the goal.
        #expect(h.model.helpers.count == 2)
        #expect(h.model.helpers.allSatisfy { !$0.escalated })
        #expect(make.runs == 1)
    }

    @Test func theModelVerifyRecordCarriesTheVersionAndAttempts() async {
        let make = FakeTool("files_make_folder", effect: .localReversible)
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_make_folder", ["name": "X"]), Turns.finish()]), tools: [make])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        let record = verifyRecords(h, id, mode: "model").first
        #expect(record?["version"]?.stringValue == IndependentVerifier.version)
        #expect(record?["result"]?.stringValue == "verified" && record?["ok"] == true)
        let attempts = record?["attempts"]?.arrayValue
        #expect(attempts?.count == 1)
        #expect(attempts?.first?["escalated"] == false && attempts?.first?["outcome"]?.stringValue == "pass")
    }

    @Test func theAttemptsOfAnUnverifiedStepAreAllLogged() async {
        let make = FakeTool("files_make_folder", effect: .localReversible)
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_make_folder", ["name": "X"]), Turns.done()], verify: { _ in uncertain }),
                        tools: [make])
        let id = await h.startApproved()
        await h.until("unverified question") { h.state(id) == .awaitingUser(.question) }
        let record = verifyRecords(h, id, mode: "model").first
        #expect(record?["version"]?.stringValue == IndependentVerifier.version)
        #expect(record?["result"]?.stringValue == "unverified")
        let attempts = record?["attempts"]?.arrayValue ?? []
        #expect(attempts.map { $0["escalated"]?.boolValue } == [false, false, true])
        #expect(attempts.allSatisfy { $0["outcome"]?.stringValue == "uncertain" })
        h.engine.stop(id)
    }

    /// A definite fail is a wrong effect (undo, retry on another route), not an unverified question.
    @Test func aDefiniteFailRetriesWithoutAskingAboutUnverified() async {
        let make = FakeTool("files_make_folder", effect: .localReversible)
        let h = Harness(model: TestModel([Turns.plan(), Turns.call("files_make_folder", ["name": "X"]), Turns.finish(), Turns.finish()],
                                         verify: failingFirst(1) { fail }),
                        tools: [make])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        let text = resultText(toolResults(h.model.actRequests[3]).first ?? [:])
        #expect(text.contains("did not verify") && text.contains("no folder X") && text.contains("Try a different route"))
        #expect(!h.log(id).contains { $0["type"]?.stringValue == "ask" })
        #expect(h.model.helpers.count == 3)   // the failed step check, the retried one, the goal
    }

    // MARK: Deterministic post-conditions

    @Test func aHoldingPostconditionNeedsNoStepVerifierCall() async {
        let dir = TempDir()
        let real = dir.file("made.txt")
        let tool = ConditionTool { _, _ in .fileExists(path: real.path, minSize: 1, sha256: nil) }
        let h = Harness(model: TestModel([systemPlan, Turns.call("make_thing"), Turns.finish()]), tools: [tool])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(h.model.helpers.count == 1)   // the goal check only
        #expect(tool.runCount == 1)
        let record = verifyRecords(h, id, mode: "deterministic").first
        #expect(record?["kind"]?.stringValue == "fileExists" && record?["result"]?.stringValue == "holds" && record?["ok"] == true)
        // The goal check re-read the held condition.
        #expect(h.log(id).contains { $0["type"]?.stringValue == "goal_check" && $0["rechecked"]?.intValue == 1 })
    }

    @Test func aFailingPostconditionIsAWrongEffectWithoutAskingTheVerifier() async {
        let dir = TempDir()
        let missing = dir.url.appendingPathComponent("never-made.txt")
        let tool = ConditionTool { _, _ in .fileExists(path: missing.path, minSize: nil, sha256: nil) }
        let h = Harness(model: TestModel([systemPlan, Turns.call("make_thing"), Turns.finish()]), tools: [tool])
        let id = await h.startApproved()
        await h.until("done") { h.state(id)?.isFinished == true }
        let result = toolResults(h.model.actRequests[2]).first ?? [:]
        #expect(result["is_error"] == true)
        #expect(resultText(result).contains("did not verify"))
        #expect(resultText(result).contains("missing"))
        #expect(verifyRecords(h, id, mode: "deterministic").first?["result"]?.stringValue == "fails")
        #expect(h.log(id).contains { $0["type"]?.stringValue == "recovery" && $0["class"]?.stringValue == "wrongEffect" })
    }

    @Test(arguments: [Postcondition.judged(rubric: "the file looks right"), .eventExists(identifier: "E1", title: nil, start: nil),
                      .all([.judged(rubric: "r")]), .blackboardHas(key: "nothing")])
    fileprivate func anUnknownPostconditionFallsThroughToTheVerifier(condition: Postcondition) async {
        let tool = ConditionTool { _, _ in condition }
        let h = Harness(model: TestModel([systemPlan, Turns.call("make_thing"), Turns.finish()]), tools: [tool])
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(h.model.helpers.count == 2 && h.model.helpers.allSatisfy { $0.purpose == .verify })
        #expect(verifyRecords(h, id, mode: "deterministic").first?["result"]?.stringValue == "unknown")
        #expect(verifyRecords(h, id, mode: "model").first?["result"]?.stringValue == "verified")
    }

    @Test func anUnknownPostconditionWithADownVerifierIsUnverifiedNotVerified() async {
        let tool = ConditionTool { _, _ in .judged(rubric: "r") }
        let h = Harness(model: TestModel([systemPlan, Turns.call("make_thing"), Turns.done()], verify: verifierDown), tools: [tool])
        let id = await h.startApproved()
        await h.until("unverified question") { h.state(id) == .awaitingUser(.question) }
        #expect(h.snapshot(id)?.pending?.requestKind == .unverified)
        #expect(tool.runCount == 1)
        h.engine.stop(id)
    }

    @Test func aRegisteredEvaluatorAnswersForItsKind() async {
        let tool = ConditionTool { _, _ in .eventExists(identifier: "E1", title: "Dinner", start: nil) }
        let h = Harness(model: TestModel([systemPlan, Turns.call("make_thing"), Turns.finish()]), tools: [tool])
        h.registry.registerEvaluator(StubEvaluator(kinds: ["eventExists"], result: .holds("the event is in Calendar")))
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(h.model.helpers.count == 1)
        let record = verifyRecords(h, id, mode: "deterministic").first
        #expect(record?["kind"]?.stringValue == "eventExists" && record?["evidence"]?.stringValue == "the event is in Calendar")
    }

    @Test func aRegisteredEvaluatorThatFailsRetriesTheStep() async {
        let tool = ConditionTool { _, _ in .eventExists(identifier: "E1", title: "Dinner", start: nil) }
        let h = Harness(model: TestModel([systemPlan, Turns.call("make_thing"), Turns.finish()]), tools: [tool])
        h.registry.registerEvaluator(StubEvaluator(kinds: ["eventExists"], result: .fails("no event with id E1 in Calendar")))
        let id = await h.startApproved()
        await h.until("done") { h.state(id)?.isFinished == true }
        let text = resultText(toolResults(h.model.actRequests[2]).first ?? [:])
        #expect(text.contains("did not verify") && text.contains("no event with id E1"))
    }

    @Test func aRegisteredEvaluatorThatCannotReadFallsThroughToTheVerifier() async {
        let tool = ConditionTool { _, _ in .eventExists(identifier: "E1", title: nil, start: nil) }
        let h = Harness(model: TestModel([systemPlan, Turns.call("make_thing"), Turns.finish()]), tools: [tool])
        h.registry.registerEvaluator(StubEvaluator(kinds: ["eventExists"], result: .unknown("this store cannot look items up")))
        let id = await h.startApproved()
        await h.until("done") { h.state(id) == .done(.succeeded) }
        #expect(h.model.helpers.count == 2)
    }

    // MARK: AX classifier

    @Test(arguments: ["not json", #"{"effect": "read"}"#, #"{"effect": "harmless", "reason": "x"}"#,
                      "```json\n{\"effect\": \"read\", \"reason\": \"x\"}\n```", ""])
    func aFailedClassificationTreatsTheAXPressAsOutward(reply: String) async {
        let model = TestModel([Turns.plan(apps: ["com.apple.Preview"], effects: [.outward], tiers: [2]),
                               Turns.call("ax_press", ["app": "com.apple.Preview", "node": 1]), Turns.finish()],
                              classify: { _ in reply })
        let h = Harness(model: model)
        h.ax.add(app: "com.apple.Preview", nodes: [AXNode(id: 1, role: "AXButton", label: "Go", actions: ["AXPress"])])
        let id = await h.startApproved()
        await h.until("confirmation") { h.state(id) == .awaitingUser(.confirmation) }
        #expect(h.ax.presses.isEmpty)
        #expect(h.model.helpers.contains { $0.purpose == .classify && $0.outputSchema == Prompts.classifyActionSchema })
        #expect(h.log(id).contains { $0["type"]?.stringValue == "classification_failed" && $0["assumed"]?.stringValue == "outward" })
        h.engine.stop(id)
    }

    @Test func aFailedClassificationOutsideTheApprovedEffectDoesNotPressEither() async {
        // The plan only approved local changes: an assumed outward press cannot run silently.
        let model = TestModel([Turns.plan(apps: ["com.apple.Preview"], tiers: [2]),
                               Turns.call("ax_press", ["app": "com.apple.Preview", "node": 1]), Turns.finish()],
                              classify: { _ in "not json" })
        let h = Harness(model: model)
        h.ax.add(app: "com.apple.Preview", nodes: [AXNode(id: 1, role: "AXButton", label: "Go", actions: ["AXPress"])])
        let id = await h.startApproved()
        await h.until("asks") {
            if case .awaitingUser = h.state(id) { return true }
            return h.state(id)?.isFinished == true
        }
        #expect(h.ax.presses.isEmpty)
        h.engine.stop(id)
    }
}
