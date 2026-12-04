import AppKit
import Foundation
import ImageIO
import QalmCore

// The step log shown in the task panel (10A.2): for every step the intent, tool, tier,
// arguments in plain words, result, duration, tokens and cost, a thumbnail of each screenshot,
// and every confirmation with what was shown and what the user answered.
//
// The engine writes the audit log (10A.5 Audit, `Autopilot/tasks/<id>/log.jsonl`) and hands the
// panel typed rows through Core: `AutopilotControlling.stepLog(for:)` returns
// `AutopilotStepLogEntry`s. This target never parses the engine's file; it only resolves the
// screenshot files the rows name.

/// Where a task's log and screenshots live.
public struct TaskLogLocation: Sendable {
    public var baseDirectory: URL

    /// `<base>/Autopilot/tasks`, with `base` the qalm Application Support folder by default.
    public init(baseDirectory: URL) { self.baseDirectory = baseDirectory }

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
    public static func markdown(snapshot: AutopilotTaskSnapshot, entries: [AutopilotStepLogEntry]) -> String {
        var out = "# Background task\n\n"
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
        case .waiting(let hold): "Waiting: \(holdTitle(hold))"
        case .done(let outcome): outcomeTitle(outcome)
        }
    }

    /// The state in words for a row: a hold carries its detail ("Waiting for Mail", "Paused: battery under 20%").
    @MainActor public static func stateWords(_ task: AutopilotTaskSnapshot) -> String {
        guard case .waiting(let hold) = task.state else { return stateTitle(task.state) }
        switch hold {
        case .resourceBusy: return task.holdDetail.map { $0 == "a free slot" ? "Waiting its turn" : "Waiting for \($0)" } ?? "Waiting its turn"
        case .battery, .thermal, .critical: return "Paused: \(task.holdDetail ?? holdTitle(hold))"
        case .courtesy:
            guard let app = task.holdDetail ?? task.app.map({ appName($0) }) else { return "Waiting until you're done" }
            return "Waiting until you leave \(app)"
        default: return "Waiting: \(task.holdDetail ?? holdTitle(hold))"
        }
    }

    /// Why a task holds on its own (r3).
    public static func holdTitle(_ hold: AutopilotHoldReason) -> String {
        switch hold {
        case .courtesy: "the app is in front"
        case .locked: "the Mac is locked"
        case .thermal: "the Mac is hot"
        case .battery: "low battery"
        case .offline: "offline"
        case .resourceBusy: "another task is using the app"
        case .rateLimited: "rate limited"
        case .critical: "the Mac needs to cool down or free memory"
        }
    }

    public static func reasonTitle(_ reason: AutopilotWaitReason) -> String {
        switch reason {
        case .confirmation: "confirm"
        case .question: "question"
        case .handover: "hand-over"
        case .outOfScope: "outside the plan"
        case .budget: "budget reached"
        case .proposal: "proposal"
        case .resume: "resume"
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
