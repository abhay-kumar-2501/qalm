import Foundation

/// Turns Messages API server-sent-event lines into `StreamEvent`s and rebuilds the assistant
/// turn's `content` array as it arrives.
///
/// Every line that starts with `data:` is one JSON event, switched on its `type`. `event:`,
/// `id:`, comment and blank lines are ignored, so the parser does not depend on blank-line
/// delimiters.
public struct SSEAccumulator {
    private var blocks: [Int: [String: JSON]] = [:]
    private var partialJSON: [Int: String] = [:]
    private var stopReason: String?
    private var usage = Usage()
    public private(set) var model: String?
    /// True after `message_stop` or an `error` event; later lines are ignored.
    public private(set) var isFinished = false

    public init() {}

    public mutating func consume(line rawLine: some StringProtocol) -> [StreamEvent] {
        guard !isFinished else { return [] }
        var line = Substring(rawLine)
        if line.hasSuffix("\r") { line = line.dropLast() }
        guard line.hasPrefix("data:") else { return [] }
        var payload = line.dropFirst(5)
        if payload.first == " " { payload = payload.dropFirst() }
        guard !payload.isEmpty else { return [] }
        guard let event = try? JSON.parse(String(payload)), let type = event["type"]?.stringValue else {
            isFinished = true
            return [.failed(.invalidResponse("A stream event was not valid JSON."))]
        }
        switch type {
        case "message_start":
            let message = event["message"]
            model = message?["model"]?.stringValue
            applyUsage(message?["usage"])
            if let content = message?["content"]?.arrayValue {
                for (i, block) in content.enumerated() {
                    if let o = block.objectValue { blocks[i] = o }
                }
            }
            return []
        case "content_block_start":
            guard let index = event["index"]?.intValue, let block = event["content_block"]?.objectValue else { return [] }
            blocks[index] = block
            if block["type"]?.stringValue == "tool_use" { partialJSON[index] = "" }
            return []
        case "content_block_delta":
            return applyDelta(event)
        case "content_block_stop":
            guard let index = event["index"]?.intValue else { return [] }
            return finishBlock(index)
        case "message_delta":
            if let reason = event["delta"]?["stop_reason"]?.stringValue { stopReason = reason }
            applyUsage(event["usage"])
            return []
        case "message_stop":
            isFinished = true
            return [.turnEnded(stopReason: stopReason ?? "end_turn", rawContent: contentData(), usage: usage)]
        case "ping":
            return []
        case "error":
            isFinished = true
            let error = event["error"]
            return [.failed(.api(status: nil,
                                 type: error?["type"]?.stringValue,
                                 message: error?["message"]?.stringValue ?? "The stream reported an error."))]
        default:
            return []   // unknown event types are ignored, as the API asks
        }
    }

    /// The content array so far, ordered by block index.
    public var content: [JSON] {
        blocks.keys.sorted().compactMap { index in blocks[index].map(JSON.object) }
    }

    public func contentData() -> Data { JSON.array(content).encoded() }

    // MARK: Private

    private mutating func applyDelta(_ event: JSON) -> [StreamEvent] {
        guard let index = event["index"]?.intValue, let delta = event["delta"],
              let deltaType = delta["type"]?.stringValue, var block = blocks[index] else { return [] }
        var events: [StreamEvent] = []
        switch deltaType {
        case "text_delta":
            let text = delta["text"]?.stringValue ?? ""
            block["text"] = .string((block["text"]?.stringValue ?? "") + text)
            if !text.isEmpty { events.append(.textDelta(text)) }
        case "input_json_delta":
            partialJSON[index, default: ""] += delta["partial_json"]?.stringValue ?? ""
        case "thinking_delta":
            block["thinking"] = .string((block["thinking"]?.stringValue ?? "") + (delta["thinking"]?.stringValue ?? ""))
        case "signature_delta":
            block["signature"] = .string((block["signature"]?.stringValue ?? "") + (delta["signature"]?.stringValue ?? ""))
        case "citations_delta":
            if let citation = delta["citation"] {
                var list = block["citations"]?.arrayValue ?? []
                list.append(citation)
                block["citations"] = .array(list)
            }
        default:
            break
        }
        blocks[index] = block
        return events
    }

    private mutating func finishBlock(_ index: Int) -> [StreamEvent] {
        guard var block = blocks[index], block["type"]?.stringValue == "tool_use" else { return [] }
        let raw = partialJSON[index] ?? ""
        partialJSON[index] = nil
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : raw
        if let parsed = try? JSON.parse(text), case .object = parsed {
            block["input"] = parsed
        } else if block["input"] == nil {
            block["input"] = .object([:])
        }
        blocks[index] = block
        return [.toolUse(id: block["id"]?.stringValue ?? "",
                         name: block["name"]?.stringValue ?? "",
                         inputJSON: Data(text.utf8))]
    }

    private mutating func applyUsage(_ json: JSON?) {
        guard let json else { return }
        if let v = json["input_tokens"]?.intValue { usage.inputTokens = v }
        if let v = json["output_tokens"]?.intValue { usage.outputTokens = v }
        if let v = json["cache_read_input_tokens"]?.intValue { usage.cacheReadInputTokens = v }
        if let v = json["cache_creation_input_tokens"]?.intValue { usage.cacheCreationInputTokens = v }
    }
}
