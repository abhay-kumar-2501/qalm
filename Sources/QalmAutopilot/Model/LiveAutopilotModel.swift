import Foundation
import QalmCore
import Synchronization

/// The streaming half of `AnthropicClient`, so the adapter can be tested with recorded events.
public protocol MessagesStreaming: Sendable {
    func stream(_ request: MessagesRequest) -> AsyncThrowingStream<StreamEvent, Error>
}

extension AnthropicClient: MessagesStreaming {}

/// Which model ID served a purpose, for pricing. Models that do not say are priced by purpose.
protocol ModelIdentifying: Sendable {
    func modelID(for purpose: AutopilotModelRequest.Purpose) -> String
}

/// The live `AutopilotModel` over Core's `AnthropicClient` (10A.4, open point 21).
///
/// Request shape, from the `claude-api` skill and Core's `MessagesRequest` (v1 §5.2):
/// - `act`: `claude-opus-5-5`, streaming, `max_tokens` 64000, adaptive thinking, effort
///   `medium` (Opus 5.5's default, set explicitly), the strict tool list in its fixed order,
///   top-level `cache_control`, and the server-side refusal fallback (`fallbacks: "default"`,
///   beta `server-side-fallback-2026-07-01`).
/// - `verify` and `classify`: `claude-haiku-5-5`, no tools, `max_tokens` 4096, effort `low`, a
///   strict JSON reply asked for in the system prompt (structured outputs need a Core change).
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

    public func modelID(for purpose: AutopilotModelRequest.Purpose) -> String {
        model(for: purpose).rawValue
    }

    func model(for purpose: AutopilotModelRequest.Purpose) -> ClaudeModel {
        if purpose == .act { return .opus }
        return haikuUnavailable.withLock { $0 } ? .opus : .haiku
    }

    /// The exact Core request for an engine request.
    static func messagesRequest(_ request: AutopilotModelRequest, model: ClaudeModel) -> MessagesRequest {
        MessagesRequest(model: model, purpose: request.purpose == .act ? .chat : .quick,
                        system: request.system, messages: request.messages,
                        tools: request.purpose == .act ? request.tools : [])
    }

    public func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        let model = model(for: request.purpose)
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

/// Parses the strict JSON reply of a `verify` or `classify` turn. Tolerates prose or a code
/// fence around the object, since structured outputs are not available through Core yet.
enum JSONReply {
    static func object(from text: String) -> [String: JSON]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return (try? JSON.parse(String(text[start...end])))?.objectValue
    }
}
