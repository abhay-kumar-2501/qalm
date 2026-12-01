import Foundation
import QalmCore

/// How a tool call is gated. Fixed in code per tool (and, for `open_file`, per target type);
/// the model has no say in it.
enum ToolPolicy: Equatable, Sendable {
    case auto
    case confirmOncePerConversation(ConfirmationRequest.Style)
    case confirmEveryTime(ConfirmationRequest.Style)
}

struct ToolOutput: Sendable, Equatable {
    var text: String
    var isError: Bool

    static func ok(_ text: String) -> ToolOutput { ToolOutput(text: text, isError: false) }
    static func error(_ text: String) -> ToolOutput { ToolOutput(text: text, isError: true) }
    static let declined = ToolOutput.error("The user declined this action.")
}

struct ToolParameter: Sendable {
    enum Kind: String, Sendable { case string, integer }
    var name: String
    var kind: Kind
    var description: String
    var required: Bool
}

protocol ClaudeTool: Sendable {
    static var name: String { get }
    static var description: String { get }
    /// Parameters in definition order.
    static var parameters: [ToolParameter] { get }
    func policy(for input: [String: JSON]) -> ToolPolicy
    /// The confirmation shown when the policy asks. Shows the exact payload.
    func confirmation(for input: [String: JSON]) -> ConfirmationRequest
    @MainActor func run(input: [String: JSON], context: AppContext) async -> ToolOutput
}

extension ClaudeTool {
    func confirmation(for input: [String: JSON]) -> ConfirmationRequest {
        ConfirmationRequest(title: "Allow Claude to use \(Self.name)?", message: "Claude wants to run this action.",
                            detail: input.isEmpty ? nil : JSON.object(input).encodedString,
                            confirmTitle: "Allow", style: .normal)
    }

    /// `name`, `description`, `input_schema` (with `additionalProperties: false` and
    /// `required`) and `strict: true`.
    static var definition: JSON {
        var properties: [String: JSON] = [:]
        for p in parameters {
            // Numeric bounds are not sent (strict schemas do not support them); tools clamp instead.
            properties[p.name] = ["type": .string(p.kind.rawValue), "description": .string(p.description)]
        }
        return [
            "name": .string(name),
            "description": .string(description),
            "input_schema": [
                "type": "object",
                "properties": .object(properties),
                "required": .array(parameters.filter(\.required).map { .string($0.name) }),
                "additionalProperties": false,
            ],
            "strict": true,
        ]
    }

    static var definitionJSON: String { definition.encodedString }

    /// Checks a parsed input against the declared parameters. Returns an error text or nil.
    static func validate(_ input: [String: JSON]) -> String? {
        let known = Set(parameters.map(\.name))
        if let extra = input.keys.sorted().first(where: { !known.contains($0) }) {
            return "Unknown parameter \"\(extra)\"."
        }
        for p in parameters {
            guard let value = input[p.name], value != .null else {
                if p.required { return "Missing required parameter \"\(p.name)\"." }
                continue
            }
            switch p.kind {
            case .string where value.stringValue == nil:
                return "Parameter \"\(p.name)\" must be a string."
            case .integer where value.intValue == nil:
                return "Parameter \"\(p.name)\" must be an integer."
            default: break
            }
        }
        return nil
    }
}

/// Runs tool calls for one conversation: validation, the confirmation policy, then the tool.
@MainActor final class ToolBox {
    /// Fixed order, so the tool definitions (and the prompt-cache prefix) never change.
    nonisolated static let standardTools: [any ClaudeTool] = [
        OpenAppTool(), OpenFileTool(), SearchFilesTool(), ReadClipboardTool(),
        WriteClipboardTool(), RunShortcutTool(), CreateNoteTool(), ReadTelemetryTool(),
    ]

    let tools: [any ClaudeTool]
    private let context: AppContext
    private let confirmer: any ConfirmationPresenting
    private var consented: Set<String> = []
    /// Spec 10B.3: inside an Automation, "any tool call Claude makes asks for confirmation,
    /// including tools that run without asking in chat. No silent tool use." With this on, every
    /// call is confirmed each time, whatever the tool's own policy says.
    let alwaysConfirm: Bool

    init(tools: [any ClaudeTool] = ToolBox.standardTools, context: AppContext,
         confirmer: (any ConfirmationPresenting)? = nil, alwaysConfirm: Bool = false) {
        self.tools = tools
        self.context = context
        self.confirmer = confirmer ?? context.confirm
        self.alwaysConfirm = alwaysConfirm
    }

    /// The policy that applies: the tool's own, raised to "every time" when `alwaysConfirm`.
    func effectivePolicy(of tool: any ClaudeTool, for input: [String: JSON]) -> ToolPolicy {
        let own = tool.policy(for: input)
        guard alwaysConfirm else { return own }
        switch own {
        case .auto: return .confirmEveryTime(.normal)
        case .confirmOncePerConversation(let style): return .confirmEveryTime(style)
        case .confirmEveryTime: return own
        }
    }

    var definitions: [JSON] { tools.map { type(of: $0).definition } }

    /// New chat: once-per-conversation consents are forgotten.
    func resetConversation() { consented.removeAll() }

    func tool(named name: String) -> (any ClaudeTool)? {
        tools.first { type(of: $0).name == name }
    }

    /// Runs one `tool_use` and returns the matching `tool_result` block.
    func execute(id: String, name: String, inputJSON: Data) async -> JSON {
        let output = await output(name: name, inputJSON: inputJSON)
        return Self.resultBlock(id: id, output: output)
    }

    func output(name: String, inputJSON: Data) async -> ToolOutput {
        guard let tool = tool(named: name) else { return .error("Unknown tool \"\(name)\".") }
        guard let parsed = try? JSON.parse(inputJSON), let input = parsed.objectValue else {
            let raw = String(decoding: inputJSON, as: UTF8.self)
            return .error(JSON.object(["INVALID_JSON": .string(raw)]).encodedString)
        }
        if let problem = type(of: tool).validate(input) { return .error(problem) }

        switch effectivePolicy(of: tool, for: input) {
        case .auto:
            break
        case .confirmEveryTime(let style):
            var request = tool.confirmation(for: input)
            request.style = style
            guard await confirmer.confirm(request) else { return .declined }
        case .confirmOncePerConversation(let style):
            let key = type(of: tool).name
            if !consented.contains(key) {
                var request = tool.confirmation(for: input)
                request.style = style
                guard await confirmer.confirm(request) else { return .declined }
                consented.insert(key)
            }
        }
        if Task.isCancelled { return .error("Cancelled by the user.") }
        return await tool.run(input: input, context: context)
    }

    static func resultBlock(id: String, output: ToolOutput) -> JSON {
        var block: [String: JSON] = [
            "type": "tool_result",
            "tool_use_id": .string(id),
            "content": .string(output.text.isEmpty ? "(no output)" : output.text),
        ]
        if output.isError { block["is_error"] = true }
        return .object(block)
    }
}
