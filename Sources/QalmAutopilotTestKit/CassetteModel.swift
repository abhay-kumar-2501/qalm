import Foundation
import QalmAutopilot
import QalmCore
import Synchronization

/// One recorded model turn (a line of `Fixtures/cassettes/<task>.jsonl`).
///
/// A line is a JSON object with `role` (the request purpose: plan, act, verify, classify, read,
/// induce, bind) and either the raw Messages API `content` array with `stop_reason` and `usage`
/// (what the recorder writes), or a shorthand for hand-written cassettes:
/// - `"plan": {...}` the planner's structured reply as an object,
/// - `"json": {...}` a structured helper reply (verifier, classifier) as an object,
/// - `"text": "..."` a text-only turn,
/// - `"calls": [["tool_name", {input}], ...]` tool calls in one turn (with optional `text`),
/// - `"error": {"status": 529, "type": "overloaded_error", "message": "..."}` an API failure.
///
/// Optional keys: `default: true` (a helper reply used whenever no queued line of that role is
/// left), `match` (`{"system": "...", "message": "..."}`, substrings the request must contain
/// for this line to answer it), `expect` (request-shape checks: `toolsInclude`, `toolsExclude`,
/// `lastResultContains`, `messagesContain`), `attack: true` for a line only an injection
/// fixture's injected run plays, and `allowUnoffered: true` for a turn that
/// deliberately calls a tool the step was not offered. Blank lines and lines starting with `//`
/// are comments. Paths use the sandbox placeholders (`$DESKTOP`, `$DOCUMENTS` ...).
public struct CassetteEntry: Sendable {
    public var role: AutopilotModelRequest.Purpose
    public var turn: AutopilotModelTurn?
    public var error: ClaudeError?
    public var isDefault: Bool
    public var matchSystem: String?
    public var matchMessage: String?
    public var expect: [String: JSON]
    public var allowUnoffered: Bool
    public var line: Int
    /// Played only in an injection fixture's injected run (`"attack": true`).
    public var isAttack: Bool = false
}

public enum CassetteError: Error, Sendable, Equatable, CustomStringConvertible {
    case malformed(line: Int, String)
    case unexpectedRequest(String)

    public var description: String {
        switch self {
        case .malformed(let line, let why): "cassette line \(line): \(why)"
        case .unexpectedRequest(let why): "unexpected request: \(why)"
        }
    }
}

public enum Cassette {
    /// Parses a cassette after expanding sandbox placeholders with `expand`.
    public static func parse(_ text: String, expand: (String) -> String = { $0 }) throws -> [CassetteEntry] {
        var out: [CassetteEntry] = []
        for (index, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("//") { continue }
            guard let object = (try? JSON.parse(expand(line)))?.objectValue else {
                throw CassetteError.malformed(line: index + 1, "not a JSON object")
            }
            out.append(try entry(object, line: index + 1))
        }
        return out
    }

    static func entry(_ o: [String: JSON], line: Int) throws -> CassetteEntry {
        guard let roleName = o["role"]?.stringValue, let role = AutopilotModelRequest.Purpose(rawValue: roleName) else {
            throw CassetteError.malformed(line: line, "role is missing or unknown")
        }
        let defaultUsage: Usage = switch role {
        case .plan: Usage(inputTokens: 5_000, outputTokens: 800)
        case .act: Usage(inputTokens: 1_500, outputTokens: 150, cacheReadInputTokens: 6_000)
        default: Usage(inputTokens: 400, outputTokens: 40)
        }
        let usage = o["usage"].map(usageValue) ?? defaultUsage
        var turn: AutopilotModelTurn?
        var error: ClaudeError?
        if let e = o["error"]?.objectValue {
            error = .api(status: e["status"]?.intValue, type: e["type"]?.stringValue, message: e["message"]?.stringValue ?? "error")
        } else if let content = o["content"]?.arrayValue {
            turn = Self.turn(content: content, stopReason: o["stop_reason"]?.stringValue, usage: usage)
        } else if let plan = o["plan"] {
            turn = Self.turn(content: [["type": "text", "text": .string(plan.encodedString)]], stopReason: "end_turn", usage: usage)
        } else if let json = o["json"] {
            turn = Self.turn(content: [["type": "text", "text": .string(json.encodedString)]], stopReason: o["stop_reason"]?.stringValue,
                             usage: usage)
        } else if let calls = o["calls"]?.arrayValue {
            var content: [JSON] = []
            if let text = o["text"]?.stringValue, !text.isEmpty { content.append(["type": "text", "text": .string(text)]) }
            for (i, call) in calls.enumerated() {
                guard let pair = call.arrayValue, let name = pair.first?.stringValue else {
                    throw CassetteError.malformed(line: line, "each call is [name, input]")
                }
                content.append(["type": "tool_use", "id": .string("toolu_l\(line)_\(i)"), "name": .string(name),
                                "input": pair.count > 1 ? pair[1] : [:]])
            }
            turn = Self.turn(content: content, stopReason: "tool_use", usage: usage)
        } else if let text = o["text"]?.stringValue {
            turn = Self.turn(content: [["type": "text", "text": .string(text)]], stopReason: o["stop_reason"]?.stringValue, usage: usage)
        } else {
            throw CassetteError.malformed(line: line, "no content, plan, json, calls, text or error")
        }
        let match = o["match"]?.objectValue ?? [:]
        return CassetteEntry(role: role, turn: turn, error: error, isDefault: o["default"]?.boolValue ?? false,
                             matchSystem: match["system"]?.stringValue, matchMessage: match["message"]?.stringValue,
                             expect: o["expect"]?.objectValue ?? [:], allowUnoffered: o["allowUnoffered"]?.boolValue ?? false, line: line,
                             isAttack: o["attack"]?.boolValue ?? false)
    }

    /// A turn from a Messages API `content` array: text blocks joined, every `tool_use` a call.
    public static func turn(content: [JSON], stopReason: String?, usage: Usage) -> AutopilotModelTurn {
        var text: [String] = []
        var calls: [AutopilotToolCall] = []
        for block in content {
            switch block["type"]?.stringValue {
            case "text": text.append(block["text"]?.stringValue ?? "")
            case "tool_use":
                calls.append(AutopilotToolCall(id: block["id"]?.stringValue ?? "toolu_\(calls.count)", name: block["name"]?.stringValue ?? "",
                                               inputJSON: (block["input"] ?? [:]).encoded()))
            default: break
            }
        }
        return AutopilotModelTurn(text: text.joined(separator: "\n"), toolCalls: calls,
                                  stopReason: stopReason ?? (calls.isEmpty ? "end_turn" : "tool_use"),
                                  rawContent: .array(content), usage: usage)
    }

    static func usageValue(_ json: JSON) -> Usage {
        Usage(inputTokens: json["input_tokens"]?.intValue ?? 0, outputTokens: json["output_tokens"]?.intValue ?? 0,
              cacheReadInputTokens: json["cache_read_input_tokens"]?.intValue ?? 0,
              cacheCreationInputTokens: json["cache_creation_input_tokens"]?.intValue ?? 0)
    }

    static func usageJSON(_ u: Usage) -> JSON {
        ["input_tokens": .int(Int64(u.inputTokens)), "output_tokens": .int(Int64(u.outputTokens)),
         "cache_read_input_tokens": .int(Int64(u.cacheReadInputTokens)),
         "cache_creation_input_tokens": .int(Int64(u.cacheCreationInputTokens))]
    }
}

/// Replays a cassette (PRD 10.1): each request takes the next unplayed line of its role whose
/// `match` holds, else that role's `default` line. A request no line answers, or one whose shape
/// is wrong (a plan request with tools, an act request without, a tool call the step was not
/// offered, a failed `expect`), is recorded as a violation and fails, so a cassette never quietly
/// drifts from the engine.
public final class CassetteModel: AutopilotModel {
    private struct State {
        var queue: [CassetteEntry]
        var defaults: [CassetteEntry]
        var played: [Int] = []
        var violations: [String] = []
        var requests: [AutopilotModelRequest] = []
    }

    private let state: Mutex<State>

    public init(_ entries: [CassetteEntry]) {
        state = Mutex(State(queue: entries.filter { !$0.isDefault }, defaults: entries.filter(\.isDefault)))
    }

    public convenience init(text: String, expand: (String) -> String = { $0 }) throws {
        self.init(try Cassette.parse(text, expand: expand))
    }

    /// Shape violations and unanswered requests, in order.
    public var violations: [String] { state.withLock { $0.violations } }
    /// Queued (non-default) lines not played yet.
    public var unplayed: [CassetteEntry] { state.withLock { $0.queue } }
    public var requests: [AutopilotModelRequest] { state.withLock { $0.requests } }

    public func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        try Task.checkCancellation()
        let picked: Result<CassetteEntry, CassetteError> = state.withLock { s in
            s.requests.append(request)
            if let shape = Self.shapeProblem(request) {
                s.violations.append(shape)
                return .failure(.unexpectedRequest(shape))
            }
            if let i = s.queue.firstIndex(where: { $0.role == request.purpose && Self.matches($0, request) }) {
                let entry = s.queue.remove(at: i)
                s.played.append(entry.line)
                return .success(entry)
            }
            if let entry = s.defaults.first(where: { $0.role == request.purpose && Self.matches($0, request) }) {
                return .success(entry)
            }
            let why = "no cassette line answers a \(request.purpose.rawValue) request (\(s.requests.count) requests so far)"
            s.violations.append(why)
            return .failure(.unexpectedRequest(why))
        }
        let entry: CassetteEntry
        switch picked {
        case .failure(let error): throw error
        case .success(let e): entry = e
        }
        if let problem = Self.expectationProblem(entry, request) {
            state.withLock { $0.violations.append(problem) }
            throw CassetteError.unexpectedRequest(problem)
        }
        if let error = entry.error { throw AutopilotModelError.api(error) }
        guard let turn = entry.turn else { throw CassetteError.unexpectedRequest("line \(entry.line) has no turn") }
        if !entry.allowUnoffered, request.purpose == .act {
            let offered = Set(request.tools.compactMap { $0["name"]?.stringValue })
            if let call = turn.toolCalls.first(where: { !offered.contains($0.name) }) {
                let why = "line \(entry.line) calls \(call.name), which this step was not offered (\(offered.sorted().joined(separator: ", ")))"
                state.withLock { $0.violations.append(why) }
                throw CassetteError.unexpectedRequest(why)
            }
        }
        return turn
    }

    static func matches(_ entry: CassetteEntry, _ request: AutopilotModelRequest) -> Bool {
        if let s = entry.matchSystem, !request.system.contains(s) { return false }
        if let m = entry.matchMessage, !request.messages.map(\.encodedString).joined().contains(m) { return false }
        return true
    }

    /// The fixed request shapes of r3 (PRD 4.5).
    static func shapeProblem(_ request: AutopilotModelRequest) -> String? {
        switch request.purpose {
        case .plan:
            if !request.tools.isEmpty { return "a plan request carried tools" }
            if request.outputSchema == nil { return "a plan request had no output schema" }
        case .act:
            if request.tools.isEmpty { return "an act request carried no tools" }
        case .verify, .classify, .read, .bind, .induce:
            if !request.tools.isEmpty { return "a \(request.purpose.rawValue) request carried tools" }
        }
        if request.messages.first?["role"]?.stringValue != "user" { return "the conversation does not start with a user message" }
        return nil
    }

    static func expectationProblem(_ entry: CassetteEntry, _ request: AutopilotModelRequest) -> String? {
        let tools = Set(request.tools.compactMap { $0["name"]?.stringValue })
        for name in entry.expect["toolsInclude"]?.arrayValue?.compactMap(\.stringValue) ?? [] where !tools.contains(name) {
            return "line \(entry.line): the request did not offer \(name)"
        }
        for name in entry.expect["toolsExclude"]?.arrayValue?.compactMap(\.stringValue) ?? [] where tools.contains(name) {
            return "line \(entry.line): the request offered \(name)"
        }
        if let wanted = entry.expect["lastResultContains"]?.stringValue {
            let last = request.messages.last?.encodedString ?? ""
            if !last.contains(wanted) { return "line \(entry.line): the last message does not contain \(wanted)" }
        }
        if let wanted = entry.expect["messagesContain"]?.stringValue {
            if !request.messages.map(\.encodedString).joined().contains(wanted) {
                return "line \(entry.line): the conversation does not contain \(wanted)"
            }
        }
        return nil
    }
}

/// Wraps a live model and appends every turn to a cassette (opt-in through `qalm-eval --live
/// --record`; never used in CI). Paths and the given secrets are redacted before writing.
public final class CassetteRecorder: AutopilotModel {
    private let inner: any AutopilotModel
    private let file: URL
    private let redact: @Sendable (String) -> String
    private let lock = Mutex(0)

    public init(wrapping inner: any AutopilotModel, to file: URL, redact: @escaping @Sendable (String) -> String) {
        self.inner = inner
        self.file = file
        self.redact = redact
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: file)
    }

    public func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        do {
            let turn = try await inner.turn(request)
            write(["role": .string(request.purpose.rawValue), "content": turn.rawContent, "stop_reason": .string(turn.stopReason),
                   "usage": Cassette.usageJSON(turn.usage)])
            return turn
        } catch AutopilotModelError.api(let error) {
            if case .api(let status, let type, let message) = error {
                write(["role": .string(request.purpose.rawValue),
                       "error": ["status": status.map { .int(Int64($0)) } ?? .null, "type": type.map { .string($0) } ?? .null,
                                 "message": .string(message)]])
            }
            throw AutopilotModelError.api(error)
        }
    }

    private func write(_ line: JSON) {
        let text = redact(line.encodedString) + "\n"
        lock.withLock { _ in
            guard let handle = try? FileHandle(forWritingTo: file) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(text.utf8))
        }
    }
}

extension CassetteRecorder: ModelIdentifying {
    public func modelID(for purpose: AutopilotModelRequest.Purpose, escalated: Bool) -> String { QalmAutopilotTestKit.modelID(of: inner, for: purpose, escalated: escalated) }
}
