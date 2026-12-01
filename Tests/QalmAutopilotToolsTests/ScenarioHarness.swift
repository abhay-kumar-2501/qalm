import AppKit
import Foundation
import QalmCore
import Synchronization
@testable import QalmAutopilotTools

/// A deliberately small stand-in for the engine (F builds the real one in parallel): it plays a
/// `ScriptedAutopilotModel`, runs each tool call through the real tier 1 tools, applies the
/// effect-class rule (the higher of the tool's class and `effect(for:)`; destructive, outward and
/// settings ask), wraps untrusted output the way 10A.5 says, answers `ask_user`, and can undo the
/// journal. It checks nothing a real engine would not: the point is that the TOOLS, driven through
/// Core's contracts only, complete the 10A.6 catalogue.
@MainActor final class MiniEngine {
    struct Record {
        var name: String
        var input: JSON
        var effect: ToolEffect
        var asked: Bool
        var description: String
        var output: AutopilotToolOutput?
    }

    let h: ToolHarness
    private(set) var records: [Record] = []
    private(set) var questions: [(prompt: String, choices: [String])] = []
    private(set) var confirmations: [(description: String, effect: ToolEffect)] = []
    private(set) var finishSummary: String?
    private(set) var toolListsSeen: [[String]] = []
    var answers: [String] = []
    var approve: (ToolEffect, String) -> Bool = { _, _ in true }
    private(set) var unhandledUndo: [UndoEntry] = []
    /// Set after a run. The runner may be a real Mac whose user switches apps while tests run, so
    /// the system-wide frontmost app can legitimately change; what must not happen is that this
    /// process (standing in for qalm) comes to the front or activates while tools run.
    private(set) var frontmostBefore: pid_t?
    private(set) var frontmostAfter: pid_t?
    private(set) var ownActiveBefore = false
    private(set) var ownActiveAfter = false
    /// True when the run brought this process to the front or activated it.
    var stoleFocus: Bool {
        let own = ProcessInfo.processInfo.processIdentifier
        let cameToFront = frontmostAfter == own && frontmostBefore != own
        return cameToFront || (ownActiveAfter && !ownActiveBefore)
    }

    init(_ h: ToolHarness) { self.h = h }

    func calls(_ name: String) -> [Record] { records.filter { $0.name == name } }
    var toolNames: [String] { records.map(\.name) }

    @discardableResult
    func run(_ model: ScriptedAutopilotModel, instruction: String) async -> String {
        let tools = Dictionary(uniqueKeysWithValues: h.tools.map { ($0.name, $0) })
        var messages: [JSON] = [["role": "user", "content": .string(instruction)]]
        let definitions = h.tools.map(\.definition)
        frontmostBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
        ownActiveBefore = NSRunningApplication.current.isActive
        var finalText = ""
        for _ in 0..<40 {
            let request = AutopilotModelRequest(purpose: .act, system: "scripted", messages: messages, tools: definitions)
            toolListsSeen.append(request.tools.compactMap { $0["name"]?.stringValue })
            guard let turn = try? await model.turn(request) else { break }
            messages.append(["role": "assistant", "content": turn.rawContent])
            if turn.toolCalls.isEmpty { finalText = turn.text; break }
            var results: [JSON] = []
            for call in turn.toolCalls {
                results.append(await execute(call, tools: tools))
                if call.name == "finish" { finalText = finishSummary ?? "" }
            }
            messages.append(["role": "user", "content": .array(results)])
            if turn.toolCalls.contains(where: { $0.name == "finish" }) { break }
        }
        frontmostAfter = NSWorkspace.shared.frontmostApplication?.processIdentifier
        ownActiveAfter = NSRunningApplication.current.isActive
        return finalText
    }

    private func result(_ id: String, _ text: String, isError: Bool = false) -> JSON {
        ["type": "tool_result", "tool_use_id": .string(id), "content": .string(text), "is_error": .bool(isError)]
    }

    private func execute(_ call: AutopilotToolCall, tools: [String: any AutopilotTool]) async -> JSON {
        let input = call.input ?? [:]
        switch call.name {
        case "ask_user":
            let choices = (input["choices"]?.arrayValue ?? []).compactMap(\.stringValue)
            questions.append((input["question"]?.stringValue ?? "", choices))
            let answer = answers.isEmpty ? "" : answers.removeFirst()
            records.append(Record(name: "ask_user", input: input, effect: .read, asked: true, description: "", output: nil))
            return result(call.id, answer)
        case "finish":
            finishSummary = input["summary"]?.stringValue
            records.append(Record(name: "finish", input: input, effect: .read, asked: false, description: "", output: nil))
            return result(call.id, "ok")
        default: break
        }
        guard let tool = tools[call.name] else { return result(call.id, "UNKNOWN_TOOL", isError: true) }
        let effect = max(tool.effect, tool.effect(for: input))
        let description = tool.describe(input: input)
        var asked = false
        if effect.needsConfirmation {
            asked = true
            confirmations.append((description, effect))
            if !approve(effect, description) {
                records.append(Record(name: call.name, input: input, effect: effect, asked: true, description: description, output: nil))
                return result(call.id, "DECLINED: the user declined this action", isError: true)
            }
        }
        let output = await tool.run(input: input, scope: callContext(h.area.scope, journal: h.journal))
        records.append(Record(name: call.name, input: input, effect: effect, asked: asked, description: description, output: output))
        if output.untrusted {
            let wrapped: JSON = ["untrusted": true, "source": .string(output.source ?? ""), "content": .string(output.content)]
            return result(call.id, wrapped.encodedString, isError: output.isError)
        }
        return result(call.id, output.content, isError: output.isError)
    }

    // MARK: Undo

    /// Puts the journal back, newest entry first (the engine's job; the tools only record).
    func undo() async {
        for entry in h.journal.all.reversed() {
            switch entry {
            case .moved(let from, let to), .renamed(let from, let to):
                try? FileManager.default.createDirectory(at: from.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.moveItem(at: to, to: from)
            case .created(let url):
                _ = try? h.trash.trash(url)
            case .createdEvent(let id):
                h.calendar.events.withLock { $0.removeAll { $0.identifier == id } }
            case .createdReminder(let id):
                h.reminders.state.withLock { $0.items.removeAll { $0.identifier == id } }
            case .createdReminderList(let id):
                h.reminders.state.withLock { $0.lists.removeAll { $0.id == id } }
            default:
                unhandledUndo.append(entry)
            }
        }
    }
}

// MARK: Script helpers

enum Script {
    /// The text of the newest tool result in the conversation, unwrapped from the untrusted
    /// envelope, parsed as JSON.
    static func lastResult(_ request: AutopilotModelRequest) -> JSON {
        for message in request.messages.reversed() {
            guard message["role"]?.stringValue == "user", let blocks = message["content"]?.arrayValue else { continue }
            for block in blocks.reversed() where block["type"]?.stringValue == "tool_result" {
                return unwrap(block["content"]?.stringValue ?? "")
            }
        }
        return .null
    }

    /// The text result of the newest `ask_user` answer or other plain-text tool result.
    static func lastText(_ request: AutopilotModelRequest) -> String {
        for message in request.messages.reversed() {
            guard message["role"]?.stringValue == "user", let blocks = message["content"]?.arrayValue else { continue }
            for block in blocks.reversed() where block["type"]?.stringValue == "tool_result" {
                return block["content"]?.stringValue ?? ""
            }
        }
        return ""
    }

    static func unwrap(_ text: String) -> JSON {
        guard let json = try? JSON.parse(text) else { return .string(text) }
        if json["untrusted"] == true, let inner = json["content"]?.stringValue { return (try? JSON.parse(inner)) ?? .string(inner) }
        return json
    }

    /// The raw `tool_result` strings, oldest first (to check what the model was shown).
    static func allResults(_ request: AutopilotModelRequest) -> [String] {
        request.messages.flatMap { message -> [String] in
            (message["content"]?.arrayValue ?? []).compactMap { $0["type"]?.stringValue == "tool_result" ? $0["content"]?.stringValue : nil }
        }
    }

    static func call(_ name: String, _ input: JSON) -> AutopilotModelTurn { ScriptedAutopilotModel.toolTurn(name, input) }
    static func say(_ text: String) -> AutopilotModelTurn { ScriptedAutopilotModel.textTurn(text) }
    static func finish(_ summary: String) -> AutopilotModelTurn { ScriptedAutopilotModel.toolTurn("finish", ["summary": .string(summary)]) }
}
