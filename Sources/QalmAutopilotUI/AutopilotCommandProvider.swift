import AppKit
import Foundation
import QalmCore

/// Decides whether a command-bar query reads as an instruction (10A.2): three or more words
/// starting with an imperative verb from a fixed list, or anything after the `do ` prefix.
public enum InstructionDetector {
    public struct Match: Equatable, Sendable {
        /// The task text: the query, or what follows `do `.
        public var instruction: String
        /// True for the `do ` prefix, which forces the row whatever the words are.
        public var forced: Bool
    }

    /// The imperative verbs of 10A.2 (and their spelling variants). "send" is deliberately absent:
    /// Autopilot prepares drafts, it does not send.
    public static let verbs: Set<String> = [
        "add", "move", "rename", "draft", "open", "find", "summarise", "summarize", "compress", "play", "make", "create",
        "set", "copy", "organise", "organize", "remind", "reply", "zip", "put", "pause", "list",
    ]

    public static let minimumWords = 3
    public static let forcePrefix = "do "

    public static func match(_ query: String) -> Match? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix(forcePrefix) {
            let rest = String(trimmed.dropFirst(forcePrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            return rest.isEmpty ? nil : Match(instruction: rest, forced: true)
        }
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        guard words.count >= minimumWords else { return nil }
        let first = words[0].lowercased().trimmingCharacters(in: .punctuationCharacters)
        return verbs.contains(first) ? Match(instruction: trimmed, forced: false) : nil
    }
}

/// "Run with Autopilot: <query>" in the command bar (10A.2): score 0.55, above the "Ask Claude"
/// fallback and below real matches. It does nothing but hand the text to `onRun`.
@MainActor public final class AutopilotCommandProvider: CommandProvider {
    public static let score = 0.55
    public let id = "autopilot.run"
    public let feature: FeatureID = .autopilot
    private let onRun: @MainActor (_ instruction: String, _ targetApp: NSRunningApplication?) -> Void

    public init(onRun: @escaping @MainActor (_ instruction: String, _ targetApp: NSRunningApplication?) -> Void) {
        self.onRun = onRun
    }

    public func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        AsyncStream { continuation in
            continuation.yield(items(for: query.text))
            continuation.finish()
        }
    }

    func items(for text: String) -> [CommandItem] {
        guard let match = InstructionDetector.match(text) else { return [] }
        let onRun = self.onRun
        let instruction = match.instruction
        return [CommandItem(
            id: "\(id):run", title: "Run as a background task: \(instruction)",
            subtitle: "Plans first, works in the background, asks before anything it cannot undo",
            icon: .symbol("airplane"), score: Self.score,
            action: { context in
                onRun(instruction, context.targetApp)
                return .dismiss
            })]
    }
}
