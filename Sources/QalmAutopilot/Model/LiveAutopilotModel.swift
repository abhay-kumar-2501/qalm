import Foundation
import QalmCore
import Synchronization

/// The streaming half of `AnthropicClient`, so the adapter can be tested with recorded events.
public protocol MessagesStreaming: Sendable {
    func stream(_ request: MessagesRequest) -> AsyncThrowingStream<StreamEvent, Error>
}

extension AnthropicClient: MessagesStreaming {}

/// Which model ID served a purpose, for pricing. Models that do not say are priced by purpose.
public protocol ModelIdentifying: Sendable {
    func modelID(for purpose: AutopilotModelRequest.Purpose, escalated: Bool) -> String
}

/// The live `AutopilotModel` over Core's `AnthropicClient` (10A.4, open point 21; r3 PRD 4.5).
///
/// Request shape, from the `claude-api` skill and Core's `MessagesRequest` (v1 §5.2):
/// - `act`: `claude-opus-5-5`, streaming, `max_tokens` 64000, adaptive thinking, effort
///   `medium` (Opus 5.5's default, set explicitly), the strict tool list in its fixed order,
///   top-level `cache_control`, and the server-side refusal fallback (`fallbacks: "default"`,
///   beta `server-side-fallback-2026-07-01`). `plan` (r3) is the same without tools. Both send
///   the system prompt as one block with an explicit cache breakpoint at its end (PRD 4.6): the
///   actor's prompt is frozen, so step conversations on the same tool set share the prefix.
/// - `verify`, `classify`, `read`, `bind`: `claude-haiku-5-5`, no tools, `max_tokens` 4096,
///   effort `low`, and structured output (`output_config.format`) when the engine passes a
///   schema (r3). An escalated `verify` goes to `claude-sonnet-5-5` at effort `medium`, with the
///   refusal fallback (Haiku 5.5 has none). `induce` uses Sonnet.
///   If Haiku is unavailable (404 or `not_found_error`) the default model answers instead, and
///   keeps answering for the rest of the session.
/// - Never sent: `temperature`, `top_p`, `top_k`, `budget_tokens`, a forced `tool_choice` (a 400
///   on Opus 5.5), an assistant prefill, `thinking: disabled` (a 400 on Opus 5.5).
///
/// Cancelling the calling task ends the stream, which cancels the HTTP request at once (Stop).
public final class LiveAutopilotModel: AutopilotModel, ModelIdentifying {
    private let client: any MessagesStreaming
    private let haikuUnavailable = Mutex(false)

    public init(client: any MessagesStreaming) {
        self.client = client
    }

    public func modelID(for purpose: AutopilotModelRequest.Purpose, escalated: Bool) -> String {
        model(for: purpose, escalated: escalated).rawValue
    }

    /// The model each purpose uses while Haiku is available (PRD 4.5 routing table).
    public static func defaultModel(for purpose: AutopilotModelRequest.Purpose, escalated: Bool) -> ClaudeModel {
        switch purpose {
        case .act, .plan: .opus
        case .verify: escalated ? .sonnet : .haiku
        case .induce: .sonnet
        case .classify, .read, .bind: .haiku
        }
    }

    func model(for purpose: AutopilotModelRequest.Purpose, escalated: Bool = false) -> ClaudeModel {
        let chosen = Self.defaultModel(for: purpose, escalated: escalated)
        if chosen == .haiku, haikuUnavailable.withLock({ $0 }) { return .opus }
        return chosen
    }

    /// The exact Core request for an engine request.
    static func messagesRequest(_ request: AutopilotModelRequest, model: ClaudeModel) -> MessagesRequest {
        let withTools = request.purpose == .act
        let long = withTools || request.purpose == .plan
        return MessagesRequest(model: model, purpose: long ? .chat : .quick,
                               system: request.system, messages: request.messages,
                               tools: withTools ? request.tools : [], outputFormat: request.outputSchema,
                               effortOverride: !long && model == .sonnet ? "medium" : nil,
                               systemCacheBreakpoint: long)
    }

    public func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        let model = model(for: request.purpose, escalated: request.escalated)
        do {
            return try await run(request, model: model)
        } catch AutopilotModelError.api(let error) where model == .haiku && Self.isModelUnavailable(error) {
            haikuUnavailable.withLock { $0 = true }
            return try await run(request, model: .opus)
        }
    }

    private func run(_ request: AutopilotModelRequest, model: ClaudeModel) async throws -> AutopilotModelTurn {
        try Task.checkCancellation()
        var text = ""
        var calls: [AutopilotToolCall] = []
        for try await event in client.stream(Self.messagesRequest(request, model: model)) {
            try Task.checkCancellation()
            switch event {
            case .textDelta(let delta):
                text += delta
            case .toolUse(let id, let name, let inputJSON):
                calls.append(AutopilotToolCall(id: id, name: name, inputJSON: inputJSON))
            case .turnEnded(let stopReason, let rawContent, let usage):
                let content = (try? JSON.parse(rawContent)) ?? .array([])
                return AutopilotModelTurn(text: text, toolCalls: calls, stopReason: stopReason,
                                          rawContent: content, usage: usage)
            case .failed(let error):
                throw AutopilotModelError.api(error)
            }
        }
        try Task.checkCancellation()
        throw AutopilotModelError.api(.network("The response ended before the turn finished."))
    }

    static func isModelUnavailable(_ error: ClaudeError) -> Bool {
        if case .api(let status, let type, _) = error {
            return status == 404 || type == "not_found_error"
        }
        return false
    }
}

/// Parses a structured-output reply strictly (r3): the whole text must be one JSON object whose
/// keys are exactly the schema's `required` keys, each of the schema's type and, for a string
/// with an `enum`, one of its values. Anything else is nil. v2 tolerated prose and code fences
/// around the object; with structured outputs a reply that is not exactly the schema is a
/// failure, which callers treat as the cautious answer.
enum StructuredReply {
    static func object(from text: String, schema: JSON) -> [String: JSON]? {
        guard let object = (try? JSON.parse(text.trimmingCharacters(in: .whitespacesAndNewlines)))?.objectValue else { return nil }
        let required = Set(schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        guard Set(object.keys) == required else { return nil }
        for (key, value) in object {
            guard let property = schema["properties"]?[key] else { return nil }
            switch property["type"]?.stringValue {
            case "string":
                guard let s = value.stringValue else { return nil }
                if let allowed = property["enum"]?.arrayValue?.compactMap(\.stringValue), !allowed.contains(s) { return nil }
            case "boolean": guard value.boolValue != nil else { return nil }
            case "array": guard value.arrayValue != nil else { return nil }
            case "integer": guard value.intValue != nil else { return nil }
            default: break
            }
        }
        return object
    }
}
