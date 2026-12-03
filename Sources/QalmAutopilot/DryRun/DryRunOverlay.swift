import Foundation
import QalmCore

/// Dry run (PRD 8.10, autonomy level 0, "Preview only"): reads run for real; every changing call
/// is replaced by its `dryRun(input:)` description and a simulated success, and the simulated
/// state is kept here so later steps see consistent results (the folder "exists", the draft
/// "exists"). Nothing is written outside the task's own folder. The report says what would be
/// created, moved, trashed, sent and to whom, which grants would be used and which steps would ask.
@MainActor final class DryRunOverlay {
    /// One simulated (or, in a real run, executed) changing call.
    struct Effect: Sendable, Equatable {
        var tool: String
        var text: String
        /// "would ask: …", "under your grant …", or nil when it would just run.
        var note: String?
    }

    private(set) var effects: [Effect] = []
    /// Paths that would exist / would be gone (standardised).
    private(set) var created: Set<String> = []
    private(set) var removed: Set<String> = []
    private(set) var drafts: [(id: String, to: [String], subject: String)] = []
    private(set) var sent: [(id: String, to: [String], subject: String)] = []
    private(set) var identifiers: Set<String> = []
    private var counter = 0

    func record(_ effect: Effect) { effects.append(effect) }

    private func nextID(_ prefix: String) -> String {
        counter += 1
        let id = "DRYRUN-\(prefix)-\(counter)"
        identifiers.insert(id)
        return id
    }

    static func key(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    private func create(_ path: String) {
        let k = Self.key(path)
        created.insert(k)
        removed.remove(k)
    }

    private func remove(_ path: String) {
        let k = Self.key(path)
        removed.insert(k)
        created.remove(k)
    }

    /// The simulated result of a changing call: the same shape the tool would return where the
    /// engine knows it, marked `dry_run`, and the overlay updated.
    func simulate(tool: String, input: JSON, describe: String) -> AutopilotToolOutput {
        let o = input.objectValue ?? [:]
        let strings: (String) -> [String] = { key in o[key].map(TaintTracker.strings(in:)) ?? [] }
        var result: [String: JSON] = ["dry_run": true, "note": .string("Preview only: nothing was changed. \(describe).")]
        var links: [String] = []
        switch tool {
        case "files_make_folder":
            for p in strings("paths") { create(p) }
            result["created"] = .array(strings("paths").map { .string(Self.key($0)) })
        case "files_move", "files_copy":
            var done: [JSON] = []
            for m in (o["moves"] ?? o["copies"])?.arrayValue ?? [] {
                guard let from = m["source"]?.stringValue, let folder = m["destination_folder"]?.stringValue else { continue }
                let to = (folder as NSString).appendingPathComponent((from as NSString).lastPathComponent)
                create(to)
                if tool == "files_move" { remove(from) }
                done.append(["from": .string(Self.key(from)), "to": .string(Self.key(to))])
                links.append(Self.key(to))
            }
            result[tool == "files_move" ? "moved" : "copied"] = .array(done)
        case "files_rename":
            var done: [JSON] = []
            for r in o["renames"]?.arrayValue ?? [] {
                guard let path = r["path"]?.stringValue, let name = r["new_name"]?.stringValue else { continue }
                let to = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name)
                remove(path)
                create(to)
                done.append(["from": .string(Self.key(path)), "to": .string(Self.key(to))])
                links.append(Self.key(to))
            }
            result["renamed"] = .array(done)
        case "files_trash":
            for p in strings("paths") { remove(p) }
            result["trashed"] = .int(Int64(strings("paths").count))
        case "files_zip":
            if let source = o["source"]?.stringValue, let folder = o["destination_folder"]?.stringValue {
                let base = o["name"]?.stringValue ?? ((source as NSString).lastPathComponent as NSString).deletingPathExtension
                let name = base.lowercased().hasSuffix(".zip") ? base : base + ".zip"
                let out = (folder as NSString).appendingPathComponent(name)
                create(out)
                result["zip"] = .string(Self.key(out))
                links.append(Self.key(out))
            }
        case "files_write_text":
            if let p = o["path"]?.stringValue {
                create(p)
                result["path"] = .string(Self.key(p))
                links.append(Self.key(p))
            }
        case "mail_create_draft", "mail_create_reply_draft":
            let id = nextID("DRAFT")
            let to = strings("to")
            drafts.append((id, to, o["subject"]?.stringValue ?? ""))
            result["draft_id"] = .string(id)
            result["sent"] = false
        case "mail_send":
            let id = nextID("SENT")
            sent.append((id, strings("to") + strings("cc"), o["subject"]?.stringValue ?? ""))
            result["sent"] = false
            result["would_send_to"] = .array((strings("to") + strings("cc")).map { .string($0) })
            result["message_id"] = .string(id)
        case "calendar_create_event":
            result["identifier"] = .string(nextID("EVENT"))
        case "reminders_create", "reminders_create_list":
            result["identifier"] = .string(nextID("REMINDER"))
        case "notes_create":
            result["id"] = .string(nextID("NOTE"))
        default:
            result["simulated"] = true
        }
        return AutopilotToolOutput(content: JSON.object(result).encodedString, resultLinks: links)
    }

    /// A read's result adjusted to the overlay: `files_stat` of a path that would exist (or be
    /// gone), and `files_list` of a folder that would gain or lose items.
    func adjust(tool: String, input: JSON, output: AutopilotToolOutput) -> AutopilotToolOutput {
        guard !output.isError else {
            if tool == "files_stat", let p = input["path"]?.stringValue, created.contains(Self.key(p)) {
                return AutopilotToolOutput(content: JSON.object(["path": .string(Self.key(p)), "exists": true, "dry_run": true]).encodedString)
            }
            if tool == "files_list", let p = input["path"]?.stringValue ?? input["folder"]?.stringValue, created.contains(Self.key(p)) {
                return AutopilotToolOutput(content: JSON.object(["folder": .string(Self.key(p)), "count": 0, "items": [], "dry_run": true]).encodedString)
            }
            return output
        }
        guard var object = (try? JSON.parse(output.content))?.objectValue else { return output }
        var out = output
        switch tool {
        case "files_stat":
            guard let p = input["path"]?.stringValue else { return output }
            let k = Self.key(p)
            if created.contains(k) { object["exists"] = true; object["dry_run"] = true }
            if removed.contains(k) { object = ["path": .string(k), "exists": false, "dry_run": true] }
        case "files_list":
            guard let folder = object["folder"]?.stringValue else { return output }
            var items = (object["items"]?.arrayValue ?? []).filter { item in
                let path = item["path"]?.stringValue ?? (folder as NSString).appendingPathComponent(item["name"]?.stringValue ?? "")
                return !removed.contains(Self.key(path))
            }
            let existing = Set(items.compactMap { $0["path"]?.stringValue.map(Self.key) })
            for k in created.sorted() where (k as NSString).deletingLastPathComponent == Self.key(folder) && !existing.contains(k) {
                items.append(["name": .string((k as NSString).lastPathComponent), "path": .string(k), "dry_run": true])
            }
            object["items"] = .array(items)
            object["count"] = .int(Int64(items.count))
        default:
            return output
        }
        out.content = JSON.object(object).encodedString
        return out
    }

    /// A post-condition the overlay can settle: what a simulated call would have made true.
    /// Nil when the overlay knows nothing about it (the real state decides).
    func evaluate(_ condition: Postcondition) -> PostconditionResult? {
        switch condition {
        case .fileExists(let path, _, _):
            if created.contains(Self.key(path)) { return .holds("would exist after the dry run (simulated)") }
            if removed.contains(Self.key(path)) { return .fails("would be gone after the dry run (simulated)") }
            return nil
        case .fileAbsent(let path):
            if removed.contains(Self.key(path)) { return .holds("would be gone after the dry run (simulated)") }
            if created.contains(Self.key(path)) { return .fails("would exist after the dry run (simulated)") }
            return nil
        case .folderContains(let path, let count):
            let k = Self.key(path)
            let real = (try? FileManager.default.contentsOfDirectory(atPath: k))?.filter { !$0.hasPrefix(".") }
                .map { (k as NSString).appendingPathComponent($0) } ?? []
            let after = Set(real.map(Self.key)).subtracting(removed)
                .union(created.filter { ($0 as NSString).deletingLastPathComponent == k })
            guard created.contains(k) || after.count != real.count || !created.isDisjoint(with: after) else { return nil }
            return after.count >= count ? .holds("\(after.count) item(s) would be there (simulated)")
                : .fails("\(after.count) item(s) would be there, not \(count) (simulated)")
        case .mailDraftExists(let recipients, let subject, _):
            let wanted = Set(recipients.map { $0.lowercased() })
            let match = drafts.contains { d in
                wanted.isSubset(of: Set(d.to.map { $0.lowercased() }))
                    && (subject.map { d.subject.localizedCaseInsensitiveContains($0) } ?? true)
            }
            return match ? .holds("the draft would exist (simulated)") : nil
        case .mailInSent(let id):
            return sent.contains { $0.id == id } || identifiers.contains(id) ? .holds("would be sent (simulated)") : nil
        case .eventExists(let identifier, _, _), .reminderExists(let identifier, _):
            return identifier.map { identifiers.contains($0) } == true ? .holds("would exist (simulated)") : nil
        case .noteContains(let identifier, _):
            return identifiers.contains(identifier) ? .holds("would exist (simulated)") : nil
        case .all(let parts):
            let results = parts.map { evaluate($0) }
            guard results.contains(where: { $0 != nil }) else { return nil }
            if let failed = results.compactMap({ $0 }).first(where: { if case .fails = $0 { true } else { false } }) { return failed }
            return results.allSatisfy({ $0 != nil }) ? .holds("every part would hold (simulated)") : nil
        case .any(let parts):
            return parts.compactMap { evaluate($0) }.first { if case .holds = $0 { true } else { false } }
        default:
            return nil
        }
    }

    /// The "what would happen" report (PRD 8.10).
    func report(costUSD: Double) -> [String] {
        var lines = effects.map { e in e.note.map { "\(e.text) (\($0))" } ?? e.text }
        if lines.isEmpty { lines = ["Nothing would change."] }
        lines.append(String(format: "Estimated cost of the real run: about $%.2f.", costUSD))
        return lines
    }
}
