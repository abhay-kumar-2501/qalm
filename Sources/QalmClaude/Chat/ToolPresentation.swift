import Foundation
import QalmCore

/// How a tool card names and summarises a call (spec 3.4 table). Pure, so tests read it directly.
struct ToolPresentation: Equatable {
    var symbol: String
    var title: String
    /// What the call targets, from its input; nil when there is nothing to show.
    var summary: String?
    var state: ToolCall.State
    var duration: TimeInterval?

    init(_ call: ToolCall) {
        let input = call.input
        func text(_ key: String) -> String? {
            guard let value = input[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return value
        }
        switch call.name {
        case OpenAppTool.name:
            (symbol, title, summary) = ("app.badge", "Open app", text("name"))
        case OpenFileTool.name:
            (symbol, title, summary) = ("doc", "Open file", text("path").map { ($0 as NSString).lastPathComponent })
        case SearchFilesTool.name:
            (symbol, title, summary) = ("magnifyingglass", "Search files", text("query").map { "“\($0)”" })
        case ReadClipboardTool.name:
            (symbol, title, summary) = ("clipboard", "Read clipboard", nil)
        case WriteClipboardTool.name:
            let count = input["text"]?.stringValue?.count
            (symbol, title, summary) = ("clipboard.fill", "Write clipboard",
                                        count.map { "\($0.formatted()) character\($0 == 1 ? "" : "s")" })
        case RunShortcutTool.name:
            (symbol, title, summary) = ("square.stack.3d.up", "Run shortcut", text("name"))
        case CreateNoteTool.name:
            (symbol, title, summary) = ("note.text.badge.plus", "Create note", text("title"))
        case ReadTelemetryTool.name:
            let categories = text("categories")
            (symbol, title, summary) = ("waveform.path.ecg", "Read telemetry", Self.categoriesSummary(categories))
        default:
            (symbol, title, summary) = ("wrench.and.screwdriver", call.name, nil)
        }
        state = call.state
        duration = call.duration
    }

    /// "Thermal, Battery & Power", or "All categories" when none (or "all") were named.
    static func categoriesSummary(_ text: String?) -> String {
        guard case .success(let set) = TelemetrySnapshot.parseCategories(text),
              set.count < MetricCategory.allCases.count else { return "All categories" }
        return MetricCategory.allCases.filter(set.contains).map(\.title).joined(separator: ", ")
    }

    /// The state as a word: "Running", "Succeeded", "Not completed", "Declined".
    var stateWord: String {
        switch state {
        case .running: return "Running"
        case .succeeded: return "Succeeded"
        case .failed: return "Not completed"
        case .declined: return "Declined"
        }
    }

    /// "0.4 s" (one decimal under 10 s, whole seconds above).
    static func durationText(_ seconds: TimeInterval) -> String {
        seconds < 10 ? String(format: "%.1f s", seconds) : "\(Int(seconds.rounded())) s"
    }

    /// "Read telemetry, succeeded, 0.4 seconds. Collapsed."
    func accessibilityLabel(expanded: Bool) -> String {
        var parts = [title]
        if let summary { parts.append(summary) }
        parts.append(stateWord.lowercased())
        var text = parts.joined(separator: ", ")
        if let duration {
            let seconds = duration < 10 ? String(format: "%.1f", duration) : "\(Int(duration.rounded()))"
            text += ", \(seconds) seconds"
        }
        return text + (expanded ? ". Expanded." : ". Collapsed.")
    }

    /// Pretty-printed JSON of the input (sorted keys), or "{}".
    static func prettyInput(_ input: [String: JSON]) -> String {
        guard !input.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: JSON.object(input).encoded()),
              let data = try? JSONSerialization.data(withJSONObject: object,
                                                     options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
