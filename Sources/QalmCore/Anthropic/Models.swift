import Foundation

/// The models qalm uses. Ids come from the Claude API model table (no date suffixes).
public enum ClaudeModel: String, Codable, Sendable, CaseIterable, Identifiable {
    case opus = "claude-opus-5-5"
    case haiku = "claude-haiku-5-5"
    /// Autopilot's escalation verifier (r3); not offered in the chat model picker.
    case sonnet = "claude-sonnet-5-5"

    /// The models the chat panel offers, in order.
    public static let chatModels: [ClaudeModel] = [.opus, .haiku]

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .opus: return "Opus"
        case .haiku: return "Haiku"
        case .sonnet: return "Sonnet"
        }
    }

    /// Server-side refusal fallback (`fallbacks: "default"`) exists for Opus 5.5 and Sonnet 5.5.
    /// Haiku 5.5 has no server-side fallback, and sending the parameter for it is pointless or an
    /// error.
    public var supportsServerFallback: Bool { self != .haiku }
}

/// How thinking is shown (`thinking.display`). The default on current models is omitted.
public enum ThinkingDisplay: String, Sendable, Equatable {
    case omitted, summarized
    /// Short between-tool progress notes (beta `thinking-display-updates-2026-08-18`).
    case updates
}

/// Server-side context editing (`context_management`, beta `context-management-2025-06-27`).
public struct ContextManagement: Sendable, Equatable {
    public enum Edit: Sendable, Equatable {
        /// `clear_tool_uses_20250919`: clears old tool results once the prompt passes
        /// `triggerInputTokens`, keeping the most recent `keepToolUses`.
        case clearToolUses(triggerInputTokens: Int? = nil, keepToolUses: Int? = nil, clearAtLeastTokens: Int? = nil,
                           excludeTools: [String] = [], clearToolInputs: Bool = false)
        /// `clear_thinking_20251015`: clears thinking blocks, keeping the last `keepTurns`.
        case clearThinking(keepTurns: Int? = nil)

        public var json: JSON {
            switch self {
            case .clearToolUses(let trigger, let keep, let atLeast, let exclude, let inputs):
                var o: [String: JSON] = ["type": "clear_tool_uses_20250919"]
                if let trigger { o["trigger"] = ["type": "input_tokens", "value": .int(Int64(trigger))] }
                if let keep { o["keep"] = ["type": "tool_uses", "value": .int(Int64(keep))] }
                if let atLeast { o["clear_at_least"] = ["type": "input_tokens", "value": .int(Int64(atLeast))] }
                if !exclude.isEmpty { o["exclude_tools"] = .array(exclude.map { .string($0) }) }
                if inputs { o["clear_tool_inputs"] = true }
                return .object(o)
            case .clearThinking(let keep):
                var o: [String: JSON] = ["type": "clear_thinking_20251015"]
                if let keep { o["keep"] = ["type": "thinking_turns", "value": .int(Int64(keep))] }
                return .object(o)
            }
        }
    }

    public var edits: [Edit]
    public init(edits: [Edit]) { self.edits = edits }

    public var json: JSON { ["edits": .array(edits.map(\.json))] }
}

public enum RequestPurpose: Sendable, Equatable {
    /// Chat panel: tools, 64k output, medium effort.
    case chat
    /// Selection actions: no tools, 4k output, low effort.
    case quick
}

/// One Messages API request. `body` produces the exact JSON sent.
///
/// The r3 fields (Autopilot v3 PRD 4.5, 12.1) are optional and additive: left at their defaults
/// the body is byte-for-byte the v2 body. Shapes and beta names from the `claude-api` skill
/// (Research 3 section 1).
public struct MessagesRequest: Sendable, Equatable {
    public static let apiVersion = "2026-10-21"
    public static let fallbackBeta = "server-side-fallback-2026-07-01"
    public static let contextManagementBeta = "context-management-2025-06-27"
    public static let taskBudgetBeta = "task-budgets-2026-03-13"
    public static let thinkingUpdatesBeta = "thinking-display-updates-2026-08-18"
    public static let advisorBeta = "advisor-tool-2026-03-01"
    /// The smallest task budget the API accepts.
    public static let minimumTaskBudget = 20_000

    public var model: ClaudeModel
    public var purpose: RequestPurpose
    public var system: String
    public var messages: [JSON]
    /// Tool definitions in their fixed order. Ignored for `.quick`.
    public var tools: [JSON]
    /// A JSON schema for structured outputs: sent as `output_config.format`
    /// `{type: "json_schema", schema}` (r3).
    public var outputFormat: JSON?
    /// Server-side context editing (r3).
    public var contextManagement: ContextManagement?
    /// Advisory token budget for the agentic loop, `output_config.task_budget` (r3); raised to
    /// the 20,000 minimum.
    public var taskBudget: Int?
    /// `thinking.display` (r3).
    public var thinkingDisplay: ThinkingDisplay?
    /// Sets `eager_input_streaming: true` on every client tool (one with an `input_schema`); the
    /// caller then validates inputs itself (r3). Server tools are left alone.
    public var eagerInputStreaming: Bool
    /// Overrides the purpose's effort ("low" … "max") (r3).
    public var effortOverride: String?
    /// Sends `system` as one text block with an explicit `cache_control` breakpoint, at the end
    /// of the static system prefix (PRD 4.6 item 3). The top-level `cache_control` stays.
    public var systemCacheBreakpoint: Bool

    public init(model: ClaudeModel, purpose: RequestPurpose, system: String, messages: [JSON], tools: [JSON] = [],
                outputFormat: JSON? = nil, contextManagement: ContextManagement? = nil, taskBudget: Int? = nil,
                thinkingDisplay: ThinkingDisplay? = nil, eagerInputStreaming: Bool = false, effortOverride: String? = nil,
                systemCacheBreakpoint: Bool = false) {
        self.model = model
        self.purpose = purpose
        self.system = system
        self.messages = messages
        self.tools = tools
        self.outputFormat = outputFormat
        self.contextManagement = contextManagement
        self.taskBudget = taskBudget
        self.thinkingDisplay = thinkingDisplay
        self.eagerInputStreaming = eagerInputStreaming
        self.effortOverride = effortOverride
        self.systemCacheBreakpoint = systemCacheBreakpoint
    }

    public var maxTokens: Int { purpose == .chat ? 64_000 : 4_096 }
    public var effort: String { effortOverride ?? (purpose == .chat ? "medium" : "low") }
    public var usesFallbacks: Bool { model.supportsServerFallback }

    /// The tools actually sent (none for `.quick`).
    private var sentTools: [JSON] { purpose == .chat ? tools : [] }

    /// Every beta the body needs, in a fixed order.
    public var betas: [String] {
        var list: [String] = []
        if usesFallbacks { list.append(Self.fallbackBeta) }
        if contextManagement != nil { list.append(Self.contextManagementBeta) }
        if taskBudget != nil { list.append(Self.taskBudgetBeta) }
        if thinkingDisplay == .updates { list.append(Self.thinkingUpdatesBeta) }
        if sentTools.contains(where: { $0["type"]?.stringValue == Self.advisorToolType }) { list.append(Self.advisorBeta) }
        return list
    }

    /// Extra headers beyond key, version and content type: the betas, comma-separated.
    public var betaHeader: String? { betas.isEmpty ? nil : betas.joined(separator: ",") }

    public var body: JSON {
        var thinking: [String: JSON] = ["type": "adaptive"]
        if let thinkingDisplay { thinking["display"] = .string(thinkingDisplay.rawValue) }
        var outputConfig: [String: JSON] = ["effort": .string(effort)]
        if let outputFormat { outputConfig["format"] = ["type": "json_schema", "schema": outputFormat] }
        if let taskBudget {
            outputConfig["task_budget"] = ["type": "tokens", "total": .int(Int64(max(taskBudget, Self.minimumTaskBudget)))]
        }
        var o: [String: JSON] = [
            "model": .string(model.rawValue),
            "max_tokens": .int(Int64(maxTokens)),
            "stream": true,
            "system": systemCacheBreakpoint
                ? [["type": "text", "text": .string(system), "cache_control": ["type": "ephemeral"]]]
                : .string(system),
            "messages": .array(messages),
            "thinking": .object(thinking),
            "output_config": .object(outputConfig),
            "cache_control": ["type": "ephemeral"],
        ]
        if !sentTools.isEmpty {
            o["tools"] = .array(eagerInputStreaming ? sentTools.map(Self.eager) : sentTools)
        }
        if let contextManagement { o["context_management"] = contextManagement.json }
        if usesFallbacks {
            o["fallbacks"] = "default"
        }
        return .object(o)
    }

    private static func eager(_ tool: JSON) -> JSON {
        guard case .object(var o) = tool, o["input_schema"] != nil else { return tool }
        o["eager_input_streaming"] = true
        return .object(o)
    }

    // MARK: r3 builders

    public static let computerToolsetType = "computer_toolset_20260801"
    public static let advisorToolType = "advisor_20260301"

    /// The computer toolset (GA, no beta, no `name`, no display size). `disabled` members are
    /// switched off through `configs` (`{"zoom": {"enabled": false}}`).
    public static func computerToolset(disabled: [String] = []) -> JSON {
        var o: [String: JSON] = ["type": .string(computerToolsetType)]
        if !disabled.isEmpty {
            o["configs"] = .object(Dictionary(uniqueKeysWithValues: disabled.sorted().map { ($0, ["enabled": false]) }))
        }
        return .object(o)
    }

    /// The `tool_result` for one computer-toolset call; it must echo `toolset_name: "computer"`.
    /// `imageJPEG` is attached for `screenshot` and `zoom`.
    public static func computerToolResult(toolUseID: String, text: String = "OK", imageJPEG: Data? = nil,
                                          isError: Bool = false) -> JSON {
        var block: [String: JSON] = ["type": "tool_result", "tool_use_id": .string(toolUseID), "toolset_name": "computer"]
        if let imageJPEG {
            block["content"] = .array([
                ["type": "text", "text": .string(text)],
                ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg",
                                             "data": .string(imageJPEG.base64EncodedString())]],
            ])
        } else {
            block["content"] = .string(text)
        }
        if isError { block["is_error"] = true }
        return .object(block)
    }

    /// The text every remaining computer call in a turn gets after one fails.
    public static let computerNotExecuted = "Not executed: an earlier computer action in this turn failed."

    /// The advisor tool (beta `advisor-tool-2026-03-01`): the executor consults `model` mid-turn.
    /// The advisor must be at least as capable as the executor (Sonnet 5.5 → Opus 5.5).
    public static func advisorTool(model: ClaudeModel, maxUses: Int? = nil) -> JSON {
        var o: [String: JSON] = ["type": .string(advisorToolType), "name": "advisor", "model": .string(model.rawValue)]
        if let maxUses { o["max_uses"] = .int(Int64(maxUses)) }
        return .object(o)
    }

    /// A mid-conversation operator note: a `{"role": "system"}` entry inside `messages` (no beta).
    /// It must follow a `user` message and be last or followed by an `assistant` turn.
    public static func systemMessage(_ text: String) -> JSON {
        ["role": "system", "content": .string(text)]
    }
}

public struct Usage: Sendable, Equatable {
    public var inputTokens = 0
    public var outputTokens = 0
    public var cacheReadInputTokens = 0
    public var cacheCreationInputTokens = 0

    /// The share of the prompt read from the cache (0 when nothing was sent).
    public var cacheHitRate: Double {
        let total = inputTokens + cacheReadInputTokens + cacheCreationInputTokens
        return total == 0 ? 0 : Double(cacheReadInputTokens) / Double(total)
    }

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
