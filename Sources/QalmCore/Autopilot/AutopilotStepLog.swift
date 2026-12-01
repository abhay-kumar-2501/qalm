import Foundation

/// One row of a task's step log (10A.2 task panel): for every step the intent, tool, tier,
/// arguments in plain words, result, duration, tokens and cost, and the screenshots taken; plus
/// every confirmation with what was shown and what the user answered. The engine builds these
/// from its audit log (10A.5), so the UI never parses the engine's file format.
public struct AutopilotStepLogEntry: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable, Equatable, CaseIterable {
        case instruction, plan, step, confirmation, classification, usage, error, note
    }

    /// Position in the log, 0-based.
    public var id: Int
    public var kind: Kind
    public var date: Date?
    /// For steps: the 1-based number of the tool call within the task.
    public var step: Int?
    /// What the step does, in words (the tool's `describe(input:)`).
    public var intent: String?
    public var tool: String?
    public var tier: AutopilotTier?
    /// The arguments in plain words (`key: value, key: value`).
    public var arguments: String
    /// The result, or for other kinds the text of the row.
    public var result: String
    public var isError: Bool
    public var durationMS: Int?
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var costUSD: Double?
    /// Confirmations: what was shown, what the user answered, whether the task had read untrusted content.
    public var prompt: String?
    public var details: [String]
    public var answer: String?
    public var tainted: Bool
    /// File names relative to the task's log folder.
    public var screenshots: [String]

    public init(id: Int, kind: Kind, date: Date? = nil, step: Int? = nil, intent: String? = nil, tool: String? = nil,
                tier: AutopilotTier? = nil, arguments: String = "", result: String = "", isError: Bool = false,
                durationMS: Int? = nil, inputTokens: Int? = nil, outputTokens: Int? = nil, costUSD: Double? = nil,
                prompt: String? = nil, details: [String] = [], answer: String? = nil, tainted: Bool = false,
                screenshots: [String] = []) {
        self.id = id
        self.kind = kind
        self.date = date
        self.step = step
        self.intent = intent
        self.tool = tool
        self.tier = tier
        self.arguments = arguments
        self.result = result
        self.isError = isError
        self.durationMS = durationMS
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.costUSD = costUSD
        self.prompt = prompt
        self.details = details
        self.answer = answer
        self.tainted = tainted
        self.screenshots = screenshots
    }
}

public extension AutopilotControlling {
    /// Default for controllers without a log (`NoAutopilot`, test fakes): empty.
    func stepLog(for id: TaskID) async -> [AutopilotStepLogEntry] { [] }

    /// Default for controllers that ignore the origin: forwards to `submit(instruction:)`.
    func submit(instruction: String, originApp: AutopilotTaskOrigin?) -> TaskID { submit(instruction: instruction) }
}
