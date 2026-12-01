import Foundation
import Synchronization

/// What the engine asks the model for. Model-agnostic: the live adapter (F) maps it to a
/// Messages API request with the exact shape, model IDs and prices from the `claude-api` skill
/// (10A.4, open point 21); tests use `ScriptedAutopilotModel`.
public struct AutopilotModelRequest: Sendable, Equatable {
    public enum Purpose: String, Sendable, Equatable, CaseIterable {
        /// Acting, with tools (the default model). In v2 this also plans.
        case act
        /// Independent step verification: no tools, structured output
        /// `{verdict, evidence, missing}` (Haiku, escalating to Sonnet; r3).
        case verify
        /// The AX-action and injection classifiers: no tools, structured output (Haiku).
        case classify
        /// The planner: no acting tools, structured output against the plan schema (r3, Opus).
        case plan
        /// A quarantined reader over untrusted content: no tools, structured output (r3, Haiku).
        case read
        /// Recipe induction after a task (r3, Sonnet).
        case induce
        /// Binding a recipe's slots to a new command (r3, Haiku).
        case bind
    }

    public var purpose: Purpose
    public var system: String
    /// The conversation, assistant content exactly as received (`AutopilotModelTurn.rawContent`).
    public var messages: [JSON]
    /// Tool definitions in their fixed order; empty for `verify` and `classify`.
    public var tools: [JSON]
    /// A JSON schema the reply must match (structured outputs, `output_config.format`); nil for
    /// free text (r3).
    public var outputSchema: JSON?
    /// Ask for the purpose's stronger model (the verifier's Haiku → Sonnet escalation; r3).
    public var escalated: Bool

    public init(purpose: Purpose, system: String, messages: [JSON], tools: [JSON] = [], outputSchema: JSON? = nil,
                escalated: Bool = false) {
        self.purpose = purpose
        self.system = system
        self.messages = messages
        self.tools = tools
        self.outputSchema = outputSchema
        self.escalated = escalated
    }
}

/// One tool call the model made.
public struct AutopilotToolCall: Sendable, Equatable {
    public var id: String
    public var name: String
    /// The input as received; may be invalid JSON (answered with an `INVALID_JSON` error result).
    public var inputJSON: Data

    public init(id: String, name: String, inputJSON: Data) {
        self.id = id
        self.name = name
        self.inputJSON = inputJSON
    }

    /// Parsed input, or nil when it is not a JSON object.
    public var input: JSON? {
        guard let parsed = try? JSON.parse(inputJSON), case .object = parsed else { return nil }
        return parsed
    }
}

/// One complete assistant turn.
public struct AutopilotModelTurn: Sendable, Equatable {
    public var text: String
    public var toolCalls: [AutopilotToolCall]
    /// `end_turn`, `tool_use`, `max_tokens`, `refusal`, `pause_turn` ...
    public var stopReason: String
    /// The `content` array exactly as received, appended to the history unmodified.
    public var rawContent: JSON
    public var usage: Usage

    public init(text: String = "", toolCalls: [AutopilotToolCall] = [], stopReason: String = "end_turn",
                rawContent: JSON = .array([]), usage: Usage = Usage()) {
        self.text = text
        self.toolCalls = toolCalls
        self.stopReason = stopReason
        self.rawContent = rawContent
        self.usage = usage
    }
}

public enum AutopilotModelError: Error, Sendable, Equatable {
    /// The API failed (missing key, network, rate limit ...).
    case api(ClaudeError)
    /// A scripted model ran out of turns.
    case scriptExhausted
}

/// The model behind the engine. Must honour task cancellation at once (Stop cancels the
/// network request).
public protocol AutopilotModel: Sendable {
    func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn
}

/// A model that plays back a script, for engine, policy and UI tests (10A.7: "a scripted model
/// that calls a tool on an app outside the plan", "a scripted model that loops" ...).
///
/// Each request consumes the next step. A step is either a fixed turn or a closure that sees the
/// request (to answer according to what the engine sent). Every request is recorded.
public final class ScriptedAutopilotModel: AutopilotModel {
    public enum Step: Sendable {
        case turn(AutopilotModelTurn)
        case respond(@Sendable (AutopilotModelRequest) -> AutopilotModelTurn)
        case fail(AutopilotModelError)
        /// Waits until the task is cancelled, then throws `CancellationError` (a stream in flight).
        case hang
    }

    private struct State {
        var steps: [Step]
        var requests: [AutopilotModelRequest] = []
    }

    private let state: Mutex<State>
    /// When set, used once the steps run out instead of failing (for "a model that loops").
    private let whenExhausted: (@Sendable (AutopilotModelRequest) -> AutopilotModelTurn)?

    public init(_ steps: [Step], whenExhausted: (@Sendable (AutopilotModelRequest) -> AutopilotModelTurn)? = nil) {
        state = Mutex(State(steps: steps))
        self.whenExhausted = whenExhausted
    }

    /// Requests received so far, oldest first.
    public var requests: [AutopilotModelRequest] { state.withLock { $0.requests } }
    /// Steps not yet consumed.
    public var remainingSteps: Int { state.withLock { $0.steps.count } }

    public func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        try Task.checkCancellation()
        let step: Step? = state.withLock { s in
            s.requests.append(request)
            return s.steps.isEmpty ? nil : s.steps.removeFirst()
        }
        switch step {
        case .turn(let turn)?: return turn
        case .respond(let body)?: return body(request)
        case .fail(let error)?: throw error
        case .hang?:
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            throw CancellationError()
        case nil:
            if let whenExhausted { return whenExhausted(request) }
            throw AutopilotModelError.scriptExhausted
        }
    }

    // MARK: Builders

    /// A turn that calls one tool with `input` (encoded as JSON). The raw content mirrors the
    /// Messages API shape so history handling is exercised.
    public static func toolTurn(_ name: String, _ input: JSON, id: String = "toolu_\(UUID().uuidString.prefix(8))",
                                text: String = "", usage: Usage = Usage(inputTokens: 100, outputTokens: 20)) -> AutopilotModelTurn {
        var content: [JSON] = []
        if !text.isEmpty { content.append(["type": "text", "text": .string(text)]) }
        content.append(["type": "tool_use", "id": .string(id), "name": .string(name), "input": input])
        return AutopilotModelTurn(text: text, toolCalls: [AutopilotToolCall(id: id, name: name, inputJSON: input.encoded())],
                                  stopReason: "tool_use", rawContent: .array(content), usage: usage)
    }

    /// A final text turn.
    public static func textTurn(_ text: String, stopReason: String = "end_turn",
                                usage: Usage = Usage(inputTokens: 100, outputTokens: 20)) -> AutopilotModelTurn {
        AutopilotModelTurn(text: text, toolCalls: [], stopReason: stopReason,
                           rawContent: .array([["type": "text", "text": .string(text)]]), usage: usage)
    }
}
