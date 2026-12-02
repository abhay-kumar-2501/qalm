import Foundation
import QalmCore

/// Turns a task's audit records (`log.jsonl`, written by `AuditLog`) into Core's typed step log
/// for the task panel and the export (10A.2). Pure; the engine reads the file off the main actor.
///
/// - a `tool_call` opens a step (intent, tool, tier, arguments); its `tool_result` fills in the
///   result, error flag and duration; `screenshot` records attach to it;
/// - a `model_turn`'s tokens and cost go to the first step it produced, or become a usage row
///   when it produced none (planning, the final answer);
/// - `ask` and the following `answer` make one confirmation row;
/// - classifications, injection scans and verification become classification and note rows;
///   state changes and timings are left out.
enum AuditStepLog {
    static func entries(from records: [[String: JSON]]) -> [AutopilotStepLogEntry] {
        var builder = Builder()
        for record in records { builder.add(record) }
        builder.flushUsage()
        return builder.entries
    }

    private struct PendingUsage {
        var date: Date?
        var input: Int
        var output: Int
        var cost: Double
        var text: String
    }

    private struct Builder {
        var entries: [AutopilotStepLogEntry] = []
        var openStep: Int?
        var openConfirmation: Int?
        var stepCount = 0
        var lastCumulativeCost = 0.0
        var pendingUsage: PendingUsage?

        mutating func append(_ entry: AutopilotStepLogEntry) -> Int {
            var entry = entry
            entry.id = entries.count
            entries.append(entry)
            return entry.id
        }

        mutating func note(_ kind: AutopilotStepLogEntry.Kind, _ date: Date?, _ text: String, isError: Bool = false) {
            _ = append(AutopilotStepLogEntry(id: 0, kind: kind, date: date, result: text, isError: isError))
        }

        mutating func flushUsage() {
            guard let usage = pendingUsage else { return }
            pendingUsage = nil
            _ = append(AutopilotStepLogEntry(id: 0, kind: .usage, date: usage.date, result: usage.text,
                                             inputTokens: usage.input, outputTokens: usage.output, costUSD: usage.cost))
        }

        mutating func add(_ r: [String: JSON]) {
            let type = r["type"]?.stringValue ?? ""
            let date = r["t"]?.stringValue.flatMap(AuditStepLog.date)
            switch type {
            case "instruction":
                _ = append(AutopilotStepLogEntry(id: 0, kind: .instruction, date: date, result: r["instruction"]?.stringValue ?? ""))
            case "plan":
                let steps = r["plan"]?["steps"]?.arrayValue ?? []
                let titles = steps.enumerated().map { i, s in "\(i + 1). \(s["title"]?.stringValue ?? "Step")" }
                _ = append(AutopilotStepLogEntry(id: 0, kind: .plan, date: date, result: "A plan of \(steps.count) step\(steps.count == 1 ? "" : "s")",
                                                 details: titles))
            case "plan_approved":
                note(.note, date, r["by"]?.stringValue == "setting" ? "Plan started by the skip-plan-card setting" : "Plan approved")
            case "plan_rejected":
                note(.note, date, "Plan sent back: \(r["reason"]?.stringValue ?? "")")
            case "model_turn":
                flushUsage()
                let usage = r["usage"]
                let cumulative = r["cost_usd"]?.doubleValue ?? lastCumulativeCost
                let cost = max(0, cumulative - lastCumulativeCost)
                lastCumulativeCost = cumulative
                pendingUsage = PendingUsage(date: date, input: usage?["input_tokens"]?.intValue ?? 0,
                                            output: usage?["output_tokens"]?.intValue ?? 0, cost: cost,
                                            text: r["text"]?.stringValue ?? "")
                if (r["tool_calls"]?.arrayValue ?? []).isEmpty { flushUsage() }
            case "tool_call":
                stepCount += 1
                var entry = AutopilotStepLogEntry(id: 0, kind: .step, date: date, step: stepCount,
                                                  intent: r["describe"]?.stringValue, tool: r["name"]?.stringValue,
                                                  tier: r["tier"]?.intValue.flatMap(AutopilotTier.init(rawValue:)),
                                                  arguments: AuditStepLog.plain(r["input"]))
                if let error = r["error"]?.stringValue {
                    entry.result = error
                    entry.isError = true
                }
                if let usage = pendingUsage {
                    pendingUsage = nil
                    entry.inputTokens = usage.input
                    entry.outputTokens = usage.output
                    entry.costUSD = usage.cost
                }
                openStep = append(entry)
            case "tool_result":
                // Parallel reads log their calls first, then their results in the same order.
                let name = r["name"]?.stringValue
                let pending = entries.indices.first { entries[$0].kind == .step && entries[$0].tool == name
                    && entries[$0].result.isEmpty && entries[$0].durationMS == nil && !entries[$0].isError }
                guard let index = pending ?? openStep.flatMap({ entries[$0].tool == name ? $0 : nil }) else {
                    note(.note, date, r["content"]?.stringValue ?? "")
                    return
                }
                entries[index].result = r["content"]?.stringValue ?? ""
                entries[index].isError = r["is_error"]?.boolValue ?? false
                entries[index].durationMS = r["duration_ms"]?.doubleValue.map { Int($0.rounded()) }
            case "screenshot":
                if let index = openStep, let file = r["file"]?.stringValue { entries[index].screenshots.append(file) }
            case "ask":
                let entry = AutopilotStepLogEntry(id: 0, kind: .confirmation, date: date,
                                                  prompt: r["prompt"]?.stringValue,
                                                  details: (r["details"]?.arrayValue ?? []).compactMap(\.stringValue),
                                                  tainted: r["tainted"]?.boolValue ?? false)
                openConfirmation = append(entry)
            case "answer":
                if let index = openConfirmation {
                    entries[index].answer = r["answer"]?.stringValue
                    openConfirmation = nil
                }
            case "classification":
                note(.classification, date, "\(r["tool"]?.stringValue ?? "action"): \(r["lexicon"]?.stringValue ?? "?") raised to \(r["haiku"]?.stringValue ?? "?")")
            case "classify":
                note(.classification, date, r["reply"]?.stringValue ?? r["error"]?.stringValue ?? "")
            case "injection_scan":
                let confirmed = r["confirmed"]?.boolValue ?? false
                note(.classification, date, "\(confirmed ? "Instructions aimed at an AI, ignored" : "No injection") in \(r["source"]?.stringValue ?? "content"): \u{201C}\(r["quote"]?.stringValue ?? "")\u{201D}")
            case "verify":
                let ok = r["ok"]?.boolValue
                let evidence = r["evidence"]?.stringValue ?? r["reply"]?.stringValue ?? r["error"]?.stringValue ?? ""
                note(.note, date, "Verified\(ok == false ? " (failed)" : ""): \(evidence)", isError: ok == false)
            case "error", "refusal":
                note(.error, date, r["message"]?.stringValue ?? r["text"]?.stringValue ?? "Error", isError: true)
            case "budget":
                note(.note, date, "Budget reached: \(r["reason"]?.stringValue ?? "")")
            case "budget_extended":
                note(.note, date, "Budget extended")
            case "app_access":
                note(.note, date, "Access to \(r["app"]?.stringValue ?? "an app") set to \(r["level"]?.stringValue ?? "?")")
            case "focus_restored":
                note(.note, date, "\(r["activated"]?.stringValue ?? "An app") came to the front; \(r["restored"]?.stringValue ?? "your app") was brought back")
            case "paused":
                note(.note, date, "Paused")
            case "resumed":
                note(.note, date, "Resumed")
            case "undo":
                note(.note, date, "Undo: " + (r["results"]?.arrayValue ?? []).compactMap(\.stringValue).joined(separator: "; "))
            case "finished":
                flushUsage()
                let summary = r["summary"]?.stringValue ?? r["reason"]?.stringValue ?? ""
                note(.note, date, "Finished (\(r["outcome"]?.stringValue ?? "?"))\(summary.isEmpty ? "" : ": \(summary)")")
            default:
                break                                // state, stop_latency and unknown records
            }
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

    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}
