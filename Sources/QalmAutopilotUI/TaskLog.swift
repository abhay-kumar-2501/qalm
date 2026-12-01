import AppKit
import Foundation
import ImageIO
import QalmCore

// The step log shown in the task panel (10A.2): for every step the intent, tool, tier,
// arguments in plain words, result, duration, tokens and cost, a thumbnail of each screenshot,
// and every confirmation with what was shown and what the user answered.
//
// The log itself is written by the engine (10A.5 Audit): `Autopilot/tasks/<id>/log.jsonl`, one JSON
// object per line, screenshots beside it. The UI target only reads it. The reader is tolerant: an
// unknown line type or a missing field never breaks the panel. The keys it understands are the
// ones in `TaskLogParser`'s documentation below; they are the contract with the engine until Core
// carries a typed log.

/// One row of the step log.
public struct TaskLogEntry: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable, Equatable {
        case instruction, plan, step, confirmation, classification, usage, error, note
    }

    public var id: Int                      // line number, 0-based
    public var kind: Kind
    public var date: Date?
    public var step: Int?
    public var intent: String?
    public var tool: String?
    public var tier: AutopilotTier?
    public var arguments: String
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
    /// Paths relative to the task's folder.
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

/// Reads `log.jsonl`. Understood keys per line (all optional except `type`):
///
/// - `type`: `instruction`, `plan`, `tool_call` (also `step`), `confirmation`, `classification`, `usage`, `error`, `note`
/// - `ts`: ISO 8601 time
/// - `tool_call`: `step` (1-based), `intent`, `tool`, `tier` (1, 2, 3 or `API`, `AX`, `VISION`), `args` (plain words
///   or a JSON object), `result`, `is_error`, `duration_ms`, `input_tokens`, `output_tokens`, `cost_usd`,
///   `screenshot` or `screenshots`
/// - `confirmation`: `prompt`, `details` (list of lines), `answer`, `tainted`, `screenshot`
/// - others: `text` or `message`
public enum TaskLogParser {
    public static func parse(_ data: Data) -> [TaskLogEntry] {
        var entries: [TaskLogEntry] = []
        let text = String(decoding: data, as: UTF8.self)
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            guard !line.isEmpty, let json = try? JSON.parse(String(line)), json.objectValue != nil else { continue }
            entries.append(entry(from: json, id: index))
        }
        return entries
    }

    static func entry(from json: JSON, id: Int) -> TaskLogEntry {
        let type = json["type"]?.stringValue ?? "note"
        let kind: TaskLogEntry.Kind
        switch type {
        case "instruction": kind = .instruction
        case "plan": kind = .plan
        case "tool_call", "step", "tool": kind = .step
        case "confirmation": kind = .confirmation
        case "classification": kind = .classification
        case "usage": kind = .usage
        case "error": kind = .error
        default: kind = .note
        }
        var screenshots = (json["screenshots"]?.arrayValue ?? []).compactMap(\.stringValue)
        if let one = json["screenshot"]?.stringValue { screenshots.append(one) }
        let generic = json["text"]?.stringValue ?? json["message"]?.stringValue ?? ""
        return TaskLogEntry(
            id: id, kind: kind,
            date: json["ts"]?.stringValue.flatMap { ISO8601DateFormatter().date(from: $0) },
            step: json["step"]?.intValue,
            intent: json["intent"]?.stringValue,
            tool: json["tool"]?.stringValue,
            tier: tier(json["tier"]),
            arguments: plain(json["args"]),
            result: json["result"]?.stringValue ?? generic,
            isError: json["is_error"]?.boolValue ?? (kind == .error),
            durationMS: json["duration_ms"]?.intValue,
            inputTokens: json["input_tokens"]?.intValue,
            outputTokens: json["output_tokens"]?.intValue,
            costUSD: json["cost_usd"]?.doubleValue,
            prompt: json["prompt"]?.stringValue,
            details: (json["details"]?.arrayValue ?? []).compactMap(\.stringValue),
            answer: json["answer"]?.stringValue,
            tainted: json["tainted"]?.boolValue ?? false,
            screenshots: screenshots)
    }

    static func tier(_ value: JSON?) -> AutopilotTier? {
        if let number = value?.intValue { return AutopilotTier(rawValue: number) }
        switch value?.stringValue?.uppercased() {
        case "API": return .directAPI
        case "AX": return .accessibility
        case "VISION": return .vision
        default: return nil
        }
    }

    /// Arguments in plain words: a string as is; an object as `key: value, key: value`.
    static func plain(_ value: JSON?) -> String {
        guard let value else { return "" }
        if let text = value.stringValue { return text }
        guard let object = value.objectValue else { return value.encodedString }
        return object.keys.sorted().map { key in
            let item = object[key] ?? .null
            return "\(key): \(item.stringValue ?? item.encodedString)"
        }.joined(separator: ", ")
    }
}

/// Where a task's log and screenshots live.
public struct TaskLogLocation: Sendable {
    public var baseDirectory: URL

    /// `<base>/Autopilot/tasks`, with `base` the qalm Application Support folder by default.
    public init(baseDirectory: URL = SettingsStore.defaultDirectory) { self.baseDirectory = baseDirectory }

    public var tasksDirectory: URL { baseDirectory.appendingPathComponent("Autopilot/tasks", isDirectory: true) }
    public func directory(for id: TaskID) -> URL { tasksDirectory.appendingPathComponent(id.rawValue, isDirectory: true) }
    public func logURL(for id: TaskID) -> URL { directory(for: id).appendingPathComponent("log.jsonl") }

    /// A screenshot's file, only when it stays inside the task's folder.
    public func screenshotURL(_ relative: String, for id: TaskID) -> URL? {
        guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else { return nil }
        let folder = directory(for: id).standardizedFileURL
        let url = folder.appendingPathComponent(relative).standardizedFileURL
        return url.path.hasPrefix(folder.path + "/") ? url : nil
    }

    /// Entries of the task's log (the last 4 MB at most); empty when there is none.
    public func load(_ id: TaskID) -> [TaskLogEntry] {
        guard let handle = try? FileHandle(forReadingFrom: logURL(for: id)) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let limit: UInt64 = 4 * 1024 * 1024
        var data = Data()
        if size > limit {
            try? handle.seek(toOffset: size - limit)
            data = (try? handle.readToEnd()) ?? Data()
            if let newline = data.firstIndex(of: 0x0A) { data = data.suffix(from: data.index(after: newline)) }
        } else {
            try? handle.seek(toOffset: 0)
            data = (try? handle.readToEnd()) ?? Data()
        }
        return TaskLogParser.parse(data)
    }
}

/// Small thumbnails of the log's screenshots, decoded without loading the full image.
public enum Thumbnailer {
    public static func thumbnail(at url: URL, maxPixel: Int = 160) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    public static func image(from data: Data, maxPixel: Int = 480) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// The step log as Markdown, for `⌘E` (10A.2).
public enum TaskLogExporter {
    public static func markdown(snapshot: AutopilotTaskSnapshot, entries: [TaskLogEntry]) -> String {
        var out = "# Autopilot task\n\n"
        out += "- Instruction: \(snapshot.instruction)\n"
        out += "- State: \(AutopilotText.stateTitle(snapshot.state))\n"
        out += "- Rounds: \(snapshot.toolRounds), cost: \(AutopilotText.cost(snapshot.costUSD)), tokens: \(snapshot.usage.inputTokens) in / \(snapshot.usage.outputTokens) out\n"
        if let summary = snapshot.summary { out += "- Summary: \(summary)\n" }
        out += "\n## Log\n\n"
        for entry in entries {
            switch entry.kind {
            case .step:
                let title = entry.intent ?? entry.tool ?? "Step"
                out += "### \(entry.step.map { "\($0). " } ?? "")\(title)\n"
                if let tool = entry.tool { out += "- Tool: `\(tool)`\(entry.tier.map { " (\($0.chip))" } ?? "")\n" }
                if !entry.arguments.isEmpty { out += "- Arguments: \(entry.arguments)\n" }
                out += "- Result: \(entry.isError ? "ERROR: " : "")\(entry.result)\n"
                if let ms = entry.durationMS { out += "- Duration: \(AutopilotText.duration(Double(ms) / 1000))\n" }
                if let input = entry.inputTokens, let output = entry.outputTokens { out += "- Tokens: \(input) in / \(output) out\n" }
                if let cost = entry.costUSD { out += "- Cost: \(AutopilotText.cost(cost))\n" }
                for shot in entry.screenshots { out += "- Screenshot: \(shot)\n" }
                out += "\n"
            case .confirmation:
                out += "### Confirmation\n- Shown: \(entry.prompt ?? "")\n"
                for line in entry.details { out += "  - \(line)\n" }
                if entry.tainted { out += "- The task had read untrusted content.\n" }
                out += "- Answer: \(entry.answer ?? "(none)")\n\n"
            default:
                let text = [entry.intent, entry.result.isEmpty ? nil : entry.result].compactMap { $0 }.joined(separator: ": ")
                out += "- \(entry.kind.rawValue.capitalized): \(text)\n"
            }
        }
        return out
    }
}

/// Plain-words formatting shared by the panel, the Island posts and the export.
public enum AutopilotText {
    public static func cost(_ usd: Double) -> String { String(format: "$%.3f", usd) }

    public static func duration(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded())
        if total < 60 { return "\(total) s" }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    public static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    public static func stateTitle(_ state: AutopilotTaskState) -> String {
        switch state {
        case .queued: "Queued"
        case .planning: "Planning"
        case .awaitingStart: "Plan ready"
        case .running: "Running"
        case .paused: "Paused"
        case .awaitingUser(let reason): "Needs you: \(reasonTitle(reason))"
        case .done(let outcome): outcomeTitle(outcome)
        }
    }

    public static func reasonTitle(_ reason: AutopilotWaitReason) -> String {
        switch reason {
        case .confirmation: "confirm"
        case .question: "question"
        case .handover: "hand-over"
        case .outOfScope: "outside the plan"
        case .budget: "budget reached"
        }
    }

    public static func outcomeTitle(_ outcome: AutopilotOutcome) -> String {
        switch outcome {
        case .succeeded: "Done"
        case .partial: "Partly done"
        case .failed: "Failed"
        case .stopped: "Stopped"
        case .interrupted: "Interrupted"
        }
    }

    /// The app name for a bundle identifier (installed apps), else the identifier's last part.
    @MainActor public static func appName(_ bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    public static func shortPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
    }
}
