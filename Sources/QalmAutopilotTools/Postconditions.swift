import EventKit
import Foundation
import QalmCore

// Deterministic post-conditions for the tier 1 tools (Autopilot v3 PRD 6.1, contract r3). Each
// changing tool that leaves code-readable state says what to check; the engine evaluates file
// kinds itself and asks the evaluators registered here for EventKit and Mail. An evaluator never
// guesses: when the state cannot be read it returns `.unknown`, and the independent verifier
// decides (fail closed).

// MARK: Lookups by identifier

/// Thrown by the default lookups, so a store that cannot look items up yields `.unknown`, never
/// a false "missing".
struct LookupUnsupported: Error {}

public extension CalendarStoring {
    /// The event with this identifier, nil when there is none. Default: unsupported (throws).
    func event(identifier: String) async throws -> CalendarEventInfo? { throw LookupUnsupported() }
}

public extension RemindersStoring {
    /// The reminder with this identifier, nil when there is none. Default: unsupported (throws).
    func reminder(identifier: String) async throws -> ReminderInfo? { throw LookupUnsupported() }
}

// MARK: Evaluators

/// `eventExists` and `reminderExists`, read from the stores the tools write to.
struct EventKitPostconditions: PostconditionEvaluating {
    let calendar: any CalendarStoring
    let reminders: any RemindersStoring
    let kinds: Set<String> = ["eventExists", "reminderExists"]

    func evaluate(_ condition: Postcondition) async -> PostconditionResult {
        do {
            switch condition {
            case .eventExists(let identifier?, let title, _):
                guard let event = try await calendar.event(identifier: identifier) else {
                    return .fails("no event with id \(identifier) in Calendar")
                }
                if let title, event.title != title { return .fails("the event's title is \u{201C}\(event.title)\u{201D}, not \u{201C}\(title)\u{201D}") }
                return .holds("the event \u{201C}\(event.title)\u{201D} is in Calendar")
            case .eventExists(nil, let title?, let start?):
                let found = try await calendar.events(from: start.addingTimeInterval(-60), to: start.addingTimeInterval(60), matching: title)
                return found.contains { $0.title == title && abs($0.start.timeIntervalSince(start)) < 60 }
                    ? .holds("an event \u{201C}\(title)\u{201D} starts at that time") : .fails("no event \u{201C}\(title)\u{201D} at that time")
            case .reminderExists(let identifier?, let title):
                guard let reminder = try await reminders.reminder(identifier: identifier) else {
                    return .fails("no reminder with id \(identifier) in Reminders")
                }
                if let title, reminder.title != title { return .fails("the reminder's title is \u{201C}\(reminder.title)\u{201D}, not \u{201C}\(title)\u{201D}") }
                return .holds("the reminder \u{201C}\(reminder.title)\u{201D} is in \(reminder.listName)")
            case .reminderExists(nil, let title?):
                let found = try await reminders.reminders(inList: nil, includeCompleted: true, matching: title)
                return found.contains { $0.title == title } ? .holds("a reminder \u{201C}\(title)\u{201D} exists") : .fails("no reminder \u{201C}\(title)\u{201D}")
            default:
                return .unknown("not enough to look the item up")
            }
        } catch is LookupUnsupported {
            return .unknown("this store cannot look items up")
        } catch {
            return .unknown("the lookup failed: \(error.localizedDescription)")
        }
    }
}

/// `mailDraftExists`: a draft in Mail's Drafts mailbox whose subject contains the text and whose
/// To recipients include every address. A script failure is `.unknown`. [T] on the target Mac:
/// that a draft saved by `mail_create_draft` is listed in `drafts mailbox` at once.
struct MailDraftPostconditions: PostconditionEvaluating {
    let apps: any AppleEventRunning
    let kinds: Set<String> = ["mailDraftExists"]

    static func script(subjectContains: String) -> String {
        """
        \(AppleScriptText.separatorPreamble)
        tell application "Mail"
        set out to ""
        repeat with m in (messages of drafts mailbox whose subject contains \(AppleScriptText.literal(subjectContains)))
        set addresses to ""
        repeat with r in to recipients of m
        set addresses to addresses & (address of r) & US
        end repeat
        set out to out & addresses & RS
        end repeat
        return out
        end tell
        """
    }

    func evaluate(_ condition: Postcondition) async -> PostconditionResult {
        guard case .mailDraftExists(let recipients, let subject, _) = condition, let subject, !subject.isEmpty else {
            return .unknown("a draft can only be found by its subject")
        }
        do {
            let records = AppleScriptText.records(try await apps.run(Self.script(subjectContains: subject)))
            let wanted = Set(recipients.map { $0.lowercased() })
            let match = records.contains { fields in
                wanted.isSubset(of: Set(fields.filter { !$0.isEmpty }.map { $0.lowercased() }))
            }
            if match { return .holds("a draft \u{201C}\(subject)\u{201D} to \(recipients.joined(separator: ", ")) is in Drafts") }
            return records.isEmpty ? .fails("no draft with the subject \u{201C}\(subject)\u{201D} is in Drafts")
                : .fails("the draft \u{201C}\(subject)\u{201D} is not addressed to \(recipients.joined(separator: ", "))")
        } catch {
            return .unknown("Mail could not be asked: \(error.localizedDescription)")
        }
    }
}

// MARK: What each changing tool checks

extension CalendarCreateEventTool {
    var supportedPostconditions: Set<String> { ["eventExists"] }
    func postcondition(input: JSON, output: AutopilotToolOutput) -> Postcondition? {
        guard let id = output.evidence["id"]?.stringValue, !id.isEmpty else { return nil }
        return .eventExists(identifier: id, title: output.evidence["title"]?.stringValue, start: nil)
    }
}

extension RemindersCreateTool {
    var supportedPostconditions: Set<String> { ["reminderExists"] }
    func postcondition(input: JSON, output: AutopilotToolOutput) -> Postcondition? {
        guard let id = output.evidence["id"]?.stringValue, !id.isEmpty else { return nil }
        return .reminderExists(identifier: id, title: output.evidence["title"]?.stringValue)
    }
}

extension MailCreateDraftTool {
    var supportedPostconditions: Set<String> { ["mailDraftExists"] }
    func postcondition(input: JSON, output: AutopilotToolOutput) -> Postcondition? {
        guard let subject = output.evidence["subject"]?.stringValue, !subject.isEmpty else { return nil }
        let to = output.evidence["to"]?.arrayValue?.compactMap(\.stringValue) ?? []
        return .mailDraftExists(recipients: to, subjectContains: subject, bodyHash: nil)
    }
}

extension FilesZipTool {
    var supportedPostconditions: Set<String> { ["fileExists"] }
    func postcondition(input: JSON, output: AutopilotToolOutput) -> Postcondition? {
        guard let path = output.evidence["path"]?.stringValue else { return nil }
        return .fileExists(path: path, minSize: output.evidence["bytes"]?.intValue.map { max(1, $0) }, sha256: nil)
    }
}

extension FilesTrashTool {
    var supportedPostconditions: Set<String> { ["fileAbsent"] }
    func postcondition(input: JSON, output: AutopilotToolOutput) -> Postcondition? {
        let paths = output.evidence["trashed"]?.arrayValue?.compactMap(\.stringValue) ?? []
        guard !paths.isEmpty else { return nil }
        return .all(paths.map { .fileAbsent(path: $0) })
    }
}
