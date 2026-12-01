import Foundation
import QalmCore

// Value types behind the chat transcript: tool calls, usage sums and the incremental Markdown
// parse of a streaming reply.

extension Usage {
    /// Field-wise sum. Kept in QalmClaude on purpose: QalmAutopilot has its own internal `+`, and a
    /// shared operator in Core would make that one ambiguous.
    func adding(_ other: Usage) -> Usage {
        Usage(inputTokens: inputTokens + other.inputTokens,
              outputTokens: outputTokens + other.outputTokens,
              cacheReadInputTokens: cacheReadInputTokens + other.cacheReadInputTokens,
              cacheCreationInputTokens: cacheCreationInputTokens + other.cacheCreationInputTokens)
    }

    /// Every prompt token: uncached input plus cache reads and writes.
    var promptTokens: Int { inputTokens + cacheReadInputTokens + cacheCreationInputTokens }

    /// Share of the prompt read from the cache, 0...1 (0 with no prompt tokens).
    var cacheReadShare: Double {
        promptTokens == 0 ? 0 : Double(cacheReadInputTokens) / Double(promptTokens)
    }
}

/// One tool call as the transcript shows it.
struct ToolCall: Equatable, Sendable {
    enum State: Equatable, Sendable { case running, succeeded, failed, declined }

    var id: String
    var name: String
    /// The parsed input; empty when Claude sent invalid JSON.
    var input: [String: JSON]
    var state: State
    var output: String?
    var startedAt: Date
    var duration: TimeInterval?

    /// The finished state for a result: declined when the output is the decline text, failed for
    /// any other error, succeeded otherwise.
    static func finishedState(isError: Bool, output: String) -> State {
        if output == ToolOutput.declined.text { return .declined }
        return isError ? .failed : .succeeded
    }
}

/// Incremental Markdown parse of one growing reply. Blocks that ended at a blank line are settled
/// and never re-parsed; each update parses only the text after the last settled point.
struct MarkdownStream: Sendable {
    private(set) var blocks: [MarkdownBlock] = []
    private var settled: [MarkdownBlock] = []
    /// UTF-8 offset in the text where the unsettled tail starts.
    private var settledOffset = 0

    /// Parses `text`, which must extend the text of the previous call (a reply only grows).
    mutating func update(_ text: String) {
        let utf8 = text.utf8
        guard settledOffset <= utf8.count else { self = MarkdownStream(); return update(text) }
        let start = utf8.index(utf8.startIndex, offsetBy: settledOffset)
        let tail = String(text[start...])
        let tailBlocks = MarkdownBlocks.parse(tail)
        blocks = settled + Self.reindexed(tailBlocks, from: settled.count)
        advance(tail: tail, tailBlocks: tailBlocks)
    }

    /// Moves the settled point to the last blank line of the tail when the blocks before it are
    /// complete (no open fence) and parsing the two halves separately gives the same blocks.
    private mutating func advance(tail: String, tailBlocks: [MarkdownBlock]) {
        guard tailBlocks.count >= 2, let blank = tail.range(of: "\n\n", options: .backwards) else { return }
        let head = String(tail[..<blank.upperBound])
        let rest = String(tail[blank.upperBound...])
        let headBlocks = MarkdownBlocks.parse(head)
        guard !headBlocks.isEmpty else { return }
        if case .code(_, true) = headBlocks.last?.kind { return }
        let restBlocks = MarkdownBlocks.parse(rest)
        let joined = headBlocks + Self.reindexed(restBlocks, from: headBlocks.count)
        guard joined == tailBlocks else { return }
        settled += Self.reindexed(headBlocks, from: settled.count)
        settledOffset += head.utf8.count
    }

    static func reindexed(_ blocks: [MarkdownBlock], from base: Int) -> [MarkdownBlock] {
        guard base != 0 else { return blocks }
        return blocks.map { b in
            MarkdownBlock(index: b.index + base, kind: b.kind, source: b.source, text: b.text, items: b.items, table: b.table)
        }
    }
}
