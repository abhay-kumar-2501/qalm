import Foundation

/// The two models Avionics uses. Ids come from the Claude API model table (no date suffixes).
public enum ClaudeModel: String, Codable, Sendable, CaseIterable, Identifiable {
    case opus = "claude-opus-5-5"
    case haiku = "claude-haiku-5-5"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .opus: return "Opus"
        case .haiku: return "Haiku"
        }
    }

    /// Server-side refusal fallback (`fallbacks: "default"`) exists for Opus 5.5. Haiku 5.5 has
    /// no server-side fallback, and sending the parameter for it is pointless or an error.
    public var supportsServerFallback: Bool { self == .opus }
}

public enum RequestPurpose: Sendable, Equatable {
    /// Chat panel: tools, 64k output, medium effort.
    case chat
    /// Selection actions: no tools, 4k output, low effort.
    case quick
}

/// One Messages API request. `body` produces the exact JSON sent.
public struct MessagesRequest: Sendable, Equatable {
    public static let apiVersion = "2026-10-21"
    public static let fallbackBeta = "server-side-fallback-2026-07-01"

    public var model: ClaudeModel
    public var purpose: RequestPurpose
    public var system: String
    public var messages: [JSON]
    /// Tool definitions in their fixed order. Ignored for `.quick`.
    public var tools: [JSON]

    public init(model: ClaudeModel, purpose: RequestPurpose, system: String, messages: [JSON], tools: [JSON] = []) {
        self.model = model
        self.purpose = purpose
        self.system = system
        self.messages = messages
        self.tools = tools
    }

    public var maxTokens: Int { purpose == .chat ? 64_000 : 4_096 }
    public var effort: String { purpose == .chat ? "medium" : "low" }
    public var usesFallbacks: Bool { model.supportsServerFallback }

    /// Extra headers beyond key, version and content type.
    public var betaHeader: String? { usesFallbacks ? Self.fallbackBeta : nil }

    public var body: JSON {
        var o: [String: JSON] = [
            "model": .string(model.rawValue),
            "max_tokens": .int(Int64(maxTokens)),
            "stream": true,
            "system": .string(system),
            "messages": .array(messages),
            "thinking": ["type": "adaptive"],
            "output_config": ["effort": .string(effort)],
            "cache_control": ["type": "ephemeral"],
        ]
        if purpose == .chat, !tools.isEmpty {
            o["tools"] = .array(tools)
        }
        if usesFallbacks {
            o["fallbacks"] = "default"
        }
        return .object(o)
    }
}

public struct Usage: Sendable, Equatable {
    public var inputTokens = 0
    public var outputTokens = 0
    public var cacheReadInputTokens = 0
    public var cacheCreationInputTokens = 0

    public init(inputTokens: Int = 0, outputTokens: Int = 0, cacheReadInputTokens: Int = 0,
                cacheCreationInputTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadInputTokens = cacheReadInputTokens
        self.cacheCreationInputTokens = cacheCreationInputTokens
    }
}

public enum ClaudeError: Error, Sendable, Equatable {
    /// No API key in the Keychain. Nothing was sent.
    case missingKey
    /// 401: the key was rejected.
    case unauthorized(String)
    /// A non-2xx response, or an `error` event in the stream.
    case api(status: Int?, type: String?, message: String)
    /// Connection lost, timed out, or the stream ended early.
    case network(String)
    /// The response could not be understood.
    case invalidResponse(String)

    public var userMessage: String {
        switch self {
        case .missingKey: return "Add an Anthropic API key to use Claude."
        case .unauthorized: return "The API key was rejected. Enter a valid key."
        case .api(let status, let type, let message):
            if type == "overloaded_error" || status == 529 { return "Claude is overloaded right now. Try again shortly." }
            if status == 429 || type == "rate_limit_error" { return "Rate limited. Try again shortly." }
            return message.isEmpty ? "The API returned an error." : message
        case .network(let message): return "Network problem: \(message)"
        case .invalidResponse(let message): return "Unexpected response: \(message)"
        }
    }

    /// Whether offering a Retry button makes sense.
    public var isRetryable: Bool {
        switch self {
        case .network: return true
        case .api(let status, let type, _):
            return status == 429 || status == 529 || (status ?? 0) >= 500
                || type == "overloaded_error" || type == "api_error" || type == "rate_limit_error"
        case .missingKey, .unauthorized, .invalidResponse: return false
        }
    }
}

public enum StreamEvent: Sendable, Equatable {
    case textDelta(String)
    /// A finished `tool_use` block. `inputJSON` is the accumulated input as received; it may be
    /// invalid JSON, which the tool loop answers with an `INVALID_JSON` error result.
    case toolUse(id: String, name: String, inputJSON: Data)
    /// The assistant turn is complete. `rawContent` is the `content` array exactly as received.
    case turnEnded(stopReason: String, rawContent: Data, usage: Usage)
    case failed(ClaudeError)
}
