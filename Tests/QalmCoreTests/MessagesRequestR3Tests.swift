import Foundation
import Testing
@testable import QalmCore

// Request shapes for the r3 additions to `MessagesRequest` (Autopilot v3 PRD 4.5, 12.1). The
// facts asserted here come from the `claude-api` research notes: beta names, field names and the
// computer toolset and advisor tool shapes.

private struct NoSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}

private let userMessage: [JSON] = [["role": "user", "content": "hi"]]

private let clientTool: JSON = ["name": "files_list", "description": "d",
                                "input_schema": ["type": "object", "properties": [:], "additionalProperties": false],
                                "strict": true]

private func chat(_ model: ClaudeModel = .opus, tools: [JSON] = [], configure: (inout MessagesRequest) -> Void = { _ in }) -> MessagesRequest {
    var request = MessagesRequest(model: model, purpose: .chat, system: "s", messages: userMessage, tools: tools)
    configure(&request)
    return request
}

private let schema: JSON = ["type": "object", "properties": ["verdict": ["type": "string"]], "required": ["verdict"],
                            "additionalProperties": false]

@Suite struct MessagesRequestR3Tests {
    // MARK: Defaults leave the v2 body alone

    @Test func defaultR3FieldsLeaveTheV2BodyUnchanged() {
        let opus = chat(.opus, tools: [clientTool])
        let body = opus.body.objectValue ?? [:]
        #expect(Set(body.keys) == ["model", "max_tokens", "stream", "system", "messages", "thinking", "output_config",
                                   "cache_control", "tools", "fallbacks"])
        #expect(body["thinking"] == ["type": "adaptive"])
        #expect(body["output_config"] == ["effort": "medium"])
        #expect(body["tools"] == [clientTool])
        #expect(opus.betaHeader == "server-side-fallback-2026-07-01")

        let haiku = MessagesRequest(model: .haiku, purpose: .quick, system: "s", messages: userMessage).body.objectValue ?? [:]
        #expect(Set(haiku.keys) == ["model", "max_tokens", "stream", "system", "messages", "thinking", "output_config", "cache_control"])
        #expect(haiku["output_config"] == ["effort": "low"])
        #expect(MessagesRequest(model: .haiku, purpose: .quick, system: "s", messages: userMessage).betaHeader == nil)
        for absent in ["format", "task_budget", "context_management"] {
            #expect(body[absent] == nil && body["output_config"]?[absent] == nil)
        }
        #expect(body["thinking"]?["display"] == nil)
        #expect(clientTool["eager_input_streaming"] == nil)
        #expect(body["tools"]?.arrayValue?.first?["eager_input_streaming"] == nil)
    }

    @Test func nothingForbiddenIsEverSent() {
        let requests = [
            chat(.opus, tools: [clientTool, MessagesRequest.computerToolset(), MessagesRequest.advisorTool(model: .opus)]) {
                $0.outputFormat = schema
                $0.taskBudget = 50_000
                $0.contextManagement = ContextManagement(edits: [.clearToolUses(triggerInputTokens: 100_000, keepToolUses: 3),
                                                                 .clearThinking(keepTurns: 1)])
                $0.thinkingDisplay = .updates
                $0.eagerInputStreaming = true
                $0.effortOverride = "high"
            },
            chat(.sonnet) { $0.outputFormat = schema },
            MessagesRequest(model: .haiku, purpose: .quick, system: "s", messages: userMessage, outputFormat: schema),
        ]
        for request in requests {
            let encoded = request.body.encodedString
            let body = request.body.objectValue ?? [:]
            for forbidden in ["temperature", "top_p", "top_k", "tool_choice", "budget_tokens"] {
                #expect(body[forbidden] == nil, "\(forbidden)")
                #expect(!encoded.contains("\"\(forbidden)\""), "\(forbidden)")
            }
            #expect(!(request.betaHeader ?? "").contains("fine-grained-tool-streaming"))
            #expect(body["thinking"]?["type"]?.stringValue == "adaptive")
        }
    }

    // MARK: Structured outputs

    @Test func structuredOutputsGoUnderOutputConfigFormat() {
        let request = chat(.opus) { $0.outputFormat = schema }
        let config = request.body["output_config"]
        #expect(config?["effort"]?.stringValue == "medium")
        #expect(config?["format"] == ["type": "json_schema", "schema": schema])
        #expect(request.body["format"] == nil)
        // Structured outputs need no beta of their own.
        #expect(request.betaHeader == "server-side-fallback-2026-07-01")
        let quick = MessagesRequest(model: .haiku, purpose: .quick, system: "s", messages: userMessage, outputFormat: schema)
        #expect(quick.body["output_config"]?["format"]?["type"]?.stringValue == "json_schema")
        #expect(quick.body["output_config"]?["effort"]?.stringValue == "low")
        #expect(quick.betaHeader == nil)
    }

    // MARK: Task budget

    @Test func taskBudgetIsOutputConfigTaskBudgetWithItsBeta() {
        let request = chat(.opus) { $0.taskBudget = 120_000 }
        #expect(request.body["output_config"]?["task_budget"] == ["type": "tokens", "total": 120_000])
        #expect(request.betas == ["server-side-fallback-2026-07-01", "task-budgets-2026-03-13"])
        #expect(request.betaHeader == "server-side-fallback-2026-07-01,task-budgets-2026-03-13")
        #expect(request.body["task_budget"] == nil)
    }

    @Test(arguments: [(0, 20_000), (1, 20_000), (19_999, 20_000), (20_000, 20_000), (20_001, 20_001), (64_000, 64_000)])
    func taskBudgetIsRaisedToTheMinimum(given: Int, sent: Int) {
        let request = chat(.opus) { $0.taskBudget = given }
        #expect(request.body["output_config"]?["task_budget"]?["total"]?.intValue == sent)
        #expect(MessagesRequest.minimumTaskBudget == 20_000)
    }

    // MARK: Context management

    @Test func contextEditingShapeAndBeta() {
        let management = ContextManagement(edits: [
            .clearToolUses(triggerInputTokens: 150_000, keepToolUses: 4, clearAtLeastTokens: 10_000, excludeTools: ["ask_user"],
                           clearToolInputs: true),
            .clearThinking(keepTurns: 2),
        ])
        let request = chat(.opus) { $0.contextManagement = management }
        let edits = request.body["context_management"]?["edits"]?.arrayValue
        #expect(edits?.count == 2)
        #expect(edits?[0] == ["type": "clear_tool_uses_20250919",
                              "trigger": ["type": "input_tokens", "value": 150_000],
                              "keep": ["type": "tool_uses", "value": 4],
                              "clear_at_least": ["type": "input_tokens", "value": 10_000],
                              "exclude_tools": ["ask_user"],
                              "clear_tool_inputs": true])
        #expect(edits?[1] == ["type": "clear_thinking_20251015", "keep": ["type": "thinking_turns", "value": 2]])
        #expect(request.betas == ["server-side-fallback-2026-07-01", "context-management-2025-06-27"])
    }

    @Test func contextEditsOmitUnsetOptions() {
        #expect(ContextManagement.Edit.clearToolUses().json == ["type": "clear_tool_uses_20250919"])
        #expect(ContextManagement.Edit.clearToolUses(triggerInputTokens: 5, keepToolUses: nil).json
            == ["type": "clear_tool_uses_20250919", "trigger": ["type": "input_tokens", "value": 5]])
        #expect(ContextManagement.Edit.clearThinking().json == ["type": "clear_thinking_20251015"])
        #expect(ContextManagement(edits: []).json == ["edits": []])
    }

    // MARK: Thinking display

    @Test func updatesNeedsItsBetaSummarizedDoesNot() {
        let updates = chat(.opus) { $0.thinkingDisplay = .updates }
        #expect(updates.body["thinking"] == ["type": "adaptive", "display": "updates"])
        #expect(updates.betas.contains("thinking-display-updates-2026-08-18"))

        let summarized = chat(.opus) { $0.thinkingDisplay = .summarized }
        #expect(summarized.body["thinking"] == ["type": "adaptive", "display": "summarized"])
        #expect(summarized.betaHeader == "server-side-fallback-2026-07-01")

        let omitted = chat(.opus) { $0.thinkingDisplay = .omitted }
        #expect(omitted.body["thinking"] == ["type": "adaptive", "display": "omitted"])
        #expect(!omitted.betas.contains("thinking-display-updates-2026-08-18"))
    }

    // MARK: Computer toolset

    @Test func computerToolsetHasNoNameAndNoDisplaySize() {
        let toolset = MessagesRequest.computerToolset()
        #expect(toolset == ["type": "computer_toolset_20260801"])
        #expect(toolset["name"] == nil && toolset["display_width_px"] == nil && toolset["display_height_px"] == nil)
        #expect(MessagesRequest.computerToolsetType == "computer_toolset_20260801")
    }

    @Test func computerToolsetConfigsSwitchMembersOff() {
        #expect(MessagesRequest.computerToolset(disabled: ["zoom"])
            == ["type": "computer_toolset_20260801", "configs": ["zoom": ["enabled": false]]])
        #expect(MessagesRequest.computerToolset(disabled: ["zoom", "drag"])["configs"]
            == ["drag": ["enabled": false], "zoom": ["enabled": false]])
    }

    @Test func computerToolsetNeedsNoBeta() {
        let request = chat(.opus, tools: [MessagesRequest.computerToolset()])
        #expect(request.betaHeader == "server-side-fallback-2026-07-01")
        #expect(request.body["tools"] == [["type": "computer_toolset_20260801"]])
        // Even on Haiku (no fallback), the toolset adds no beta.
        #expect(chat(.haiku, tools: [MessagesRequest.computerToolset()]).betaHeader == nil)
    }

    @Test func everyComputerToolResultEchoesTheToolsetName() {
        let plain = MessagesRequest.computerToolResult(toolUseID: "toolu_1")
        #expect(plain == ["type": "tool_result", "tool_use_id": "toolu_1", "toolset_name": "computer", "content": "OK"])

        let image = MessagesRequest.computerToolResult(toolUseID: "toolu_2", text: "shot", imageJPEG: Data([0xFF, 0xD8, 0xFF]))
        #expect(image["toolset_name"]?.stringValue == "computer")
        let parts = image["content"]?.arrayValue
        #expect(parts?[0] == ["type": "text", "text": "shot"])
        #expect(parts?[1]["type"]?.stringValue == "image")
        #expect(parts?[1]["source"]?["media_type"]?.stringValue == "image/jpeg")
        #expect(parts?[1]["source"]?["data"]?.stringValue == Data([0xFF, 0xD8, 0xFF]).base64EncodedString())
        #expect(image["is_error"] == nil)

        let failed = MessagesRequest.computerToolResult(toolUseID: "toolu_3", text: "no", isError: true)
        #expect(failed["toolset_name"]?.stringValue == "computer" && failed["is_error"] == true)
        #expect(MessagesRequest.computerNotExecuted.hasPrefix("Not executed"))
    }

    // MARK: Advisor

    @Test func advisorToolShapeAndBeta() {
        let advisor = MessagesRequest.advisorTool(model: .opus)
        #expect(advisor == ["type": "advisor_20260301", "name": "advisor", "model": "claude-opus-5-5"])
        #expect(MessagesRequest.advisorTool(model: .opus, maxUses: 2)["max_uses"]?.intValue == 2)
        let request = chat(.sonnet, tools: [advisor])
        #expect(request.betaHeader == "server-side-fallback-2026-07-01,advisor-tool-2026-03-01")
        #expect(request.body["tools"] == [advisor])
        // Not listed, no beta.
        #expect(!chat(.sonnet, tools: [clientTool]).betas.contains("advisor-tool-2026-03-01"))
    }

    @Test func quickRequestsSendNoToolsAndSoNoAdvisorBeta() {
        let quick = MessagesRequest(model: .haiku, purpose: .quick, system: "s", messages: userMessage,
                                    tools: [MessagesRequest.advisorTool(model: .opus)])
        #expect(quick.body["tools"] == nil)
        #expect(quick.betaHeader == nil)
    }

    // MARK: Eager input streaming

    @Test func eagerInputStreamingMarksClientToolsOnly() {
        let computer = MessagesRequest.computerToolset()
        let advisor = MessagesRequest.advisorTool(model: .opus)
        let request = chat(.opus, tools: [clientTool, computer, advisor]) { $0.eagerInputStreaming = true }
        let tools = request.body["tools"]?.arrayValue ?? []
        #expect(tools.count == 3)
        #expect(tools[0]["eager_input_streaming"] == true)
        #expect(tools[0]["name"]?.stringValue == "files_list" && tools[0]["strict"] == true)
        #expect(tools[1] == computer && tools[1]["eager_input_streaming"] == nil)
        #expect(tools[2] == advisor && tools[2]["eager_input_streaming"] == nil)
        // No beta header for it, ever.
        #expect(!request.betas.contains { $0.contains("fine-grained") })
        // Off by default.
        let off = chat(.opus, tools: [clientTool])
        #expect(off.body["tools"]?.arrayValue?[0]["eager_input_streaming"] == nil)
    }

    // MARK: Operator note

    @Test func systemMessageIsAPlainRoleEntryWithoutBeta() {
        let note = MessagesRequest.systemMessage("The user is on battery.")
        #expect(note == ["role": "system", "content": "The user is on battery."])
        let messages: [JSON] = [["role": "user", "content": "go"], note, ["role": "assistant", "content": "ok"]]
        let request = MessagesRequest(model: .opus, purpose: .chat, system: "s", messages: messages)
        #expect(request.body["messages"]?.arrayValue?[1] == note)
        #expect(request.betaHeader == "server-side-fallback-2026-07-01")
    }

    // MARK: Fallback

    @Test(arguments: [(ClaudeModel.opus, true), (.sonnet, true), (.haiku, false)])
    func fallbackOnOpusAndSonnetNeverHaiku(model: ClaudeModel, expected: Bool) {
        for purpose in [RequestPurpose.chat, .quick] {
            let request = MessagesRequest(model: model, purpose: purpose, system: "s", messages: userMessage)
            #expect(request.usesFallbacks == expected)
            #expect(model.supportsServerFallback == expected)
            #expect((request.body["fallbacks"]?.stringValue == "default") == expected)
            #expect(request.betas.contains("server-side-fallback-2026-07-01") == expected)
        }
    }

    // MARK: Betas

    @Test func severalBetasShareOneCommaSeparatedHeaderInAFixedOrder() {
        let request = chat(.opus, tools: [MessagesRequest.advisorTool(model: .opus)]) {
            $0.thinkingDisplay = .updates
            $0.taskBudget = 30_000
            $0.contextManagement = ContextManagement(edits: [.clearThinking()])
        }
        #expect(request.betas == ["server-side-fallback-2026-07-01", "context-management-2025-06-27", "task-budgets-2026-03-13",
                                  "thinking-display-updates-2026-08-18", "advisor-tool-2026-03-01"])
        #expect(request.betaHeader == request.betas.joined(separator: ","))
        #expect(MessagesRequest.fallbackBeta == "server-side-fallback-2026-07-01")
        #expect(MessagesRequest.contextManagementBeta == "context-management-2025-06-27")
        #expect(MessagesRequest.taskBudgetBeta == "task-budgets-2026-03-13")
        #expect(MessagesRequest.thinkingUpdatesBeta == "thinking-display-updates-2026-08-18")
        #expect(MessagesRequest.advisorBeta == "advisor-tool-2026-03-01")
    }

    @Test func theClientSetsOneAnthropicBetaHeaderWithEveryBeta() {
        let client = AnthropicClient(secrets: NoSecrets())
        let request = chat(.opus) {
            $0.taskBudget = 25_000
            $0.contextManagement = ContextManagement(edits: [.clearToolUses()])
            $0.outputFormat = schema
        }
        let urlRequest = client.urlRequest(for: request, apiKey: "k")
        #expect(urlRequest.value(forHTTPHeaderField: "anthropic-beta")
            == "server-side-fallback-2026-07-01,context-management-2025-06-27,task-budgets-2026-03-13")
        let body = (try? JSON.parse(urlRequest.httpBody ?? Data())) ?? .null
        #expect(body["output_config"]?["task_budget"]?["total"]?.intValue == 25_000)
        #expect(body["output_config"]?["format"]?["schema"] == schema)
        let none = client.urlRequest(for: MessagesRequest(model: .haiku, purpose: .quick, system: "s", messages: userMessage), apiKey: "k")
        #expect(none.value(forHTTPHeaderField: "anthropic-beta") == nil)
    }

    // MARK: Effort and models

    @Test func effortOverrideReplacesThePurposeDefault() {
        #expect(chat(.opus).effort == "medium")
        #expect(MessagesRequest(model: .haiku, purpose: .quick, system: "s", messages: userMessage).effort == "low")
        let sonnet = MessagesRequest(model: .sonnet, purpose: .quick, system: "s", messages: userMessage, effortOverride: "medium")
        #expect(sonnet.body["output_config"]?["effort"]?.stringValue == "medium")
        #expect(sonnet.body["model"]?.stringValue == "claude-sonnet-5-5")
        #expect(sonnet.body["fallbacks"]?.stringValue == "default")
        #expect(chat(.opus) { $0.effortOverride = "max" }.body["output_config"]?["effort"]?.stringValue == "max")
    }

    @Test func sonnetIsAnAutopilotModelNotAChatChoice() {
        #expect(ClaudeModel.sonnet.rawValue == "claude-sonnet-5-5")
        #expect(ClaudeModel.chatModels == [.opus, .haiku])
        #expect(ClaudeModel.sonnet.displayName == "Sonnet")
        #expect(ClaudeModel.allCases.contains(.sonnet))
    }

    // MARK: Usage

    @Test func cacheHitRateIsTheCachedShareOfThePrompt() {
        #expect(Usage().cacheHitRate == 0)
        #expect(Usage(inputTokens: 100, outputTokens: 50).cacheHitRate == 0)
        #expect(Usage(inputTokens: 100, cacheReadInputTokens: 300).cacheHitRate == 0.75)
        #expect(Usage(inputTokens: 0, cacheReadInputTokens: 900, cacheCreationInputTokens: 100).cacheHitRate == 0.9)
        #expect(Usage(inputTokens: 10, outputTokens: 999, cacheReadInputTokens: 0, cacheCreationInputTokens: 90).cacheHitRate == 0)
        #expect(Usage(cacheReadInputTokens: 5).cacheHitRate == 1)
    }
}
