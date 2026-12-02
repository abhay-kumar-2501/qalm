import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmAutopilotTools

// Autopilot r3 post-conditions that only this target can read: EventKit and Mail evaluators, and
// what each changing tool says to check (PRD 6.1). No real EventKit or Mail is touched.

private let start = Date(timeIntervalSince1970: 1_796_414_400) // 2026-12-04T20:00:00Z

private struct StoreFailure: Error, LocalizedError {
    var errorDescription: String? { "the store is closed" }
}

/// A calendar that can look events up by identifier.
private final class LookupCalendar: CalendarStoring {
    let items = Mutex<[CalendarEventInfo]>([])
    let failure = Mutex<(any Error)?>(nil)

    func add(_ id: String, _ title: String, at date: Date = start) {
        items.withLock { $0.append(CalendarEventInfo(identifier: id, title: title, start: date, end: date.addingTimeInterval(3600))) }
    }

    func events(from start: Date, to end: Date, matching query: String?) async throws -> [CalendarEventInfo] {
        if let error = failure.withLock({ $0 }) { throw error }
        return items.withLock { $0 }.filter { $0.start >= start && $0.start < end }
            .filter { event in query.map { event.title.localizedCaseInsensitiveContains($0) } ?? true }
    }

    func createEvent(_ draft: EventDraft) async throws -> CalendarEventInfo { throw StoreFailure() }

    func event(identifier: String) async throws -> CalendarEventInfo? {
        if let error = failure.withLock({ $0 }) { throw error }
        return items.withLock { $0 }.first { $0.identifier == identifier }
    }
}

private final class LookupReminders: RemindersStoring {
    let items = Mutex<[ReminderInfo]>([])
    let failure = Mutex<(any Error)?>(nil)

    func add(_ id: String, _ title: String, list: String = "Reminders") {
        items.withLock { $0.append(ReminderInfo(identifier: id, title: title, listName: list)) }
    }

    func reminders(inList list: String?, includeCompleted: Bool, matching query: String?) async throws -> [ReminderInfo] {
        if let error = failure.withLock({ $0 }) { throw error }
        return items.withLock { $0 }.filter { item in query.map { item.title.localizedCaseInsensitiveContains($0) } ?? true }
    }

    func createList(title: String) async throws -> (identifier: String, title: String) { throw StoreFailure() }
    func createReminder(_ draft: ReminderDraft) async throws -> ReminderInfo { throw StoreFailure() }

    func reminder(identifier: String) async throws -> ReminderInfo? {
        if let error = failure.withLock({ $0 }) { throw error }
        return items.withLock { $0 }.first { $0.identifier == identifier }
    }
}

@Suite struct EventKitPostconditionTests {
    private func evaluator(_ calendar: any CalendarStoring = LookupCalendar(),
                           _ reminders: any RemindersStoring = LookupReminders()) -> EventKitPostconditions {
        EventKitPostconditions(calendar: calendar, reminders: reminders)
    }

    @Test func declaresItsKinds() {
        #expect(evaluator().kinds == ["eventExists", "reminderExists"])
    }

    // MARK: Events

    @Test func anEventHoldsByIdentifierAndTitle() async {
        let calendar = LookupCalendar()
        calendar.add("E1", "Dinner with Sam")
        let byID = await evaluator(calendar).evaluate(.eventExists(identifier: "E1", title: nil, start: nil))
        #expect(byID == .holds("the event \u{201C}Dinner with Sam\u{201D} is in Calendar"))
        let withTitle = await evaluator(calendar).evaluate(.eventExists(identifier: "E1", title: "Dinner with Sam", start: nil))
        guard case .holds = withTitle else { Issue.record("\(withTitle)"); return }
    }

    @Test func anEventFailsWhenItIsMissingOrTheTitleDiffers() async {
        let calendar = LookupCalendar()
        calendar.add("E1", "Dinner with Sam")
        let missing = await evaluator(calendar).evaluate(.eventExists(identifier: "E9", title: nil, start: nil))
        #expect(missing == .fails("no event with id E9 in Calendar"))
        let wrongTitle = await evaluator(calendar).evaluate(.eventExists(identifier: "E1", title: "Lunch", start: nil))
        guard case .fails(let why) = wrongTitle else { Issue.record("\(wrongTitle)"); return }
        #expect(why.contains("Dinner with Sam") && why.contains("Lunch"))
    }

    @Test func aStoreWithoutLookupIsUnknownNeverMissing() async {
        // FakeCalendar keeps the protocol's default `event(identifier:)`, which is unsupported.
        let result = await evaluator(FakeCalendar()).evaluate(.eventExists(identifier: "EVT-1", title: nil, start: nil))
        #expect(result == .unknown("this store cannot look items up"))
        let reminders = await evaluator(LookupCalendar(), FakeReminders()).evaluate(.reminderExists(identifier: "REM-1", title: nil))
        #expect(reminders == .unknown("this store cannot look items up"))
    }

    @Test func aStoreThatThrowsIsUnknown() async {
        let calendar = LookupCalendar()
        calendar.failure.withLock { $0 = StoreFailure() }
        let byID = await evaluator(calendar).evaluate(.eventExists(identifier: "E1", title: nil, start: nil))
        guard case .unknown(let why) = byID else { Issue.record("\(byID)"); return }
        #expect(why.contains("the lookup failed") && why.contains("the store is closed"))
        let bySearch = await evaluator(calendar).evaluate(.eventExists(identifier: nil, title: "Dinner", start: start))
        guard case .unknown = bySearch else { Issue.record("\(bySearch)"); return }
    }

    @Test func anEventIsFoundByTitleAndStart() async {
        let calendar = LookupCalendar()
        calendar.add("E1", "Dinner", at: start)
        let found = await evaluator(calendar).evaluate(.eventExists(identifier: nil, title: "Dinner", start: start))
        guard case .holds = found else { Issue.record("\(found)"); return }
        let nearby = await evaluator(calendar).evaluate(.eventExists(identifier: nil, title: "Dinner", start: start.addingTimeInterval(30)))
        guard case .holds = nearby else { Issue.record("\(nearby)"); return }
    }

    @Test func aSearchFailsForAnotherTitleOrAnotherTime() async {
        let calendar = LookupCalendar()
        calendar.add("E1", "Dinner", at: start)
        let otherTitle = await evaluator(calendar).evaluate(.eventExists(identifier: nil, title: "Lunch", start: start))
        #expect(otherTitle == .fails("no event \u{201C}Lunch\u{201D} at that time"))
        let wrongCase = await evaluator(calendar).evaluate(.eventExists(identifier: nil, title: "dinner", start: start))
        guard case .fails = wrongCase else { Issue.record("\(wrongCase)"); return }
        let later = await evaluator(calendar).evaluate(.eventExists(identifier: nil, title: "Dinner", start: start.addingTimeInterval(7200)))
        guard case .fails = later else { Issue.record("\(later)"); return }
    }

    @Test func anEventWithNothingToLookUpIsUnknown() async {
        let e = evaluator()
        for condition in [Postcondition.eventExists(identifier: nil, title: nil, start: nil),
                          .eventExists(identifier: nil, title: "Dinner", start: nil),
                          .eventExists(identifier: nil, title: nil, start: start)] {
            guard case .unknown = await e.evaluate(condition) else { Issue.record("\(condition)"); continue }
        }
    }

    // MARK: Reminders

    @Test func aReminderHoldsByIdentifier() async {
        let reminders = LookupReminders()
        reminders.add("R1", "Email Sam", list: "Action items")
        let result = await evaluator(LookupCalendar(), reminders).evaluate(.reminderExists(identifier: "R1", title: "Email Sam"))
        #expect(result == .holds("the reminder \u{201C}Email Sam\u{201D} is in Action items"))
    }

    @Test func aReminderFailsWhenMissingOrRetitled() async {
        let reminders = LookupReminders()
        reminders.add("R1", "Email Sam")
        let missing = await evaluator(LookupCalendar(), reminders).evaluate(.reminderExists(identifier: "R2", title: nil))
        #expect(missing == .fails("no reminder with id R2 in Reminders"))
        let retitled = await evaluator(LookupCalendar(), reminders).evaluate(.reminderExists(identifier: "R1", title: "Call Sam"))
        guard case .fails(let why) = retitled else { Issue.record("\(retitled)"); return }
        #expect(why.contains("Email Sam") && why.contains("Call Sam"))
    }

    @Test func aReminderIsFoundByTitle() async {
        let reminders = LookupReminders()
        reminders.add("R1", "Email Sam")
        reminders.add("R2", "Email Samantha")
        let found = await evaluator(LookupCalendar(), reminders).evaluate(.reminderExists(identifier: nil, title: "Email Sam"))
        #expect(found == .holds("a reminder \u{201C}Email Sam\u{201D} exists"))
        // The store matches by substring; the evaluator wants the exact title.
        let partial = await evaluator(LookupCalendar(), reminders).evaluate(.reminderExists(identifier: nil, title: "Email"))
        #expect(partial == .fails("no reminder \u{201C}Email\u{201D}"))
        let none = await evaluator(LookupCalendar(), reminders).evaluate(.reminderExists(identifier: nil, title: "Water plants"))
        guard case .fails = none else { Issue.record("\(none)"); return }
    }

    @Test func aReminderStoreThatThrowsIsUnknown() async {
        let reminders = LookupReminders()
        reminders.failure.withLock { $0 = StoreFailure() }
        for condition in [Postcondition.reminderExists(identifier: "R1", title: nil), .reminderExists(identifier: nil, title: "x")] {
            guard case .unknown(let why) = await evaluator(LookupCalendar(), reminders).evaluate(condition) else {
                Issue.record("\(condition)")
                continue
            }
            #expect(why.contains("the lookup failed"))
        }
        let nothing = await evaluator().evaluate(.reminderExists(identifier: nil, title: nil))
        guard case .unknown = nothing else { Issue.record("\(nothing)"); return }
    }

    @Test func otherKindsAreUnknown() async {
        let result = await evaluator().evaluate(.fileAbsent(path: "/x"))
        guard case .unknown = result else { Issue.record("\(result)"); return }
    }
}

@Suite struct MailDraftPostconditionTests {
    private let us = AppleScriptText.fieldSeparator
    private let rs = AppleScriptText.recordSeparator

    /// One draft as the script returns it: each address followed by US, the draft by RS.
    private func record(_ addresses: String...) -> String { addresses.map { $0 + us }.joined() + rs }

    private func evaluate(_ apps: FakeAppleEvents, recipients: [String] = ["sam@example.com"], subject: String? = "Invoice") async -> PostconditionResult {
        await MailDraftPostconditions(apps: apps).evaluate(.mailDraftExists(recipients: recipients, subjectContains: subject, bodyHash: nil))
    }

    @Test func declaresItsKind() {
        #expect(MailDraftPostconditions(apps: FakeAppleEvents()).kinds == ["mailDraftExists"])
    }

    @Test func aMatchingDraftHolds() async {
        let apps = FakeAppleEvents()
        apps.queue(record("sam@example.com"))
        let result = await evaluate(apps)
        guard case .holds(let why) = result else { Issue.record("\(result)"); return }
        #expect(why.contains("Invoice") && why.contains("sam@example.com"))
    }

    @Test func recipientsMatchIgnoringCaseAndExtraRecipientsAreFine() async {
        let apps = FakeAppleEvents()
        apps.queue(record("SAM@Example.com", "lee@example.com"))
        guard case .holds = await evaluate(apps) else { Issue.record("case or extra recipients"); return }
        let both = FakeAppleEvents()
        both.queue(record("lee@example.com", "sam@example.com"))
        guard case .holds = await evaluate(both, recipients: ["sam@example.com", "lee@example.com"]) else { Issue.record("two"); return }
    }

    @Test func aDraftToSomeoneElseFails() async {
        let apps = FakeAppleEvents()
        apps.queue(record("lee@example.com"))
        let result = await evaluate(apps)
        guard case .fails(let why) = result else { Issue.record("\(result)"); return }
        #expect(why.contains("not addressed to sam@example.com"))
        let partial = FakeAppleEvents()
        partial.queue(record("sam@example.com"))
        guard case .fails = await evaluate(partial, recipients: ["sam@example.com", "lee@example.com"]) else { Issue.record("missing one"); return }
    }

    @Test func anotherDraftWithTheSubjectCanMatch() async {
        let apps = FakeAppleEvents()
        apps.queue(record("lee@example.com") + record("sam@example.com"))
        guard case .holds = await evaluate(apps) else { Issue.record("second draft should match"); return }
    }

    @Test func noDraftAtAllFails() async {
        let apps = FakeAppleEvents()
        apps.queue("")
        let result = await evaluate(apps)
        guard case .fails(let why) = result else { Issue.record("\(result)"); return }
        #expect(why.contains("no draft with the subject") && why.contains("Invoice"))
    }

    @Test func aScriptErrorIsUnknownNotMissing() async {
        let apps = FakeAppleEvents()
        apps.queueFailure(AppleEventError(number: -1743, message: "not allowed"))
        let result = await evaluate(apps)
        guard case .unknown(let why) = result else { Issue.record("\(result)"); return }
        #expect(why.contains("Mail could not be asked"))
    }

    @Test(arguments: [nil, ""] as [String?])
    func aMissingSubjectIsUnknownAndNoScriptRuns(subject: String?) async {
        let apps = FakeAppleEvents()
        let result = await evaluate(apps, subject: subject)
        #expect(result == .unknown("a draft can only be found by its subject"))
        #expect(apps.sent.isEmpty)
    }

    @Test func otherKindsAreUnknownAndNoScriptRuns() async {
        let apps = FakeAppleEvents()
        let result = await MailDraftPostconditions(apps: apps).evaluate(.mailInSent(messageID: "M1"))
        guard case .unknown = result else { Issue.record("\(result)"); return }
        #expect(apps.sent.isEmpty)
    }

    @Test func noRecipientsToCheckMeansAnyDraftWithTheSubjectHolds() async {
        let apps = FakeAppleEvents()
        apps.queue(record("lee@example.com"))
        guard case .holds = await evaluate(apps, recipients: []) else { Issue.record("no recipients wanted"); return }
    }

    @Test func theScriptEscapesTheSubjectAndReadsOnlyDrafts() async {
        let nasty = "a\" & (do shell script \"x\") & \""
        let script = MailDraftPostconditions.script(subjectContains: nasty)
        #expect(script.contains("subject contains " + AppleScriptText.literal(nasty)))
        #expect(script.contains("subject contains \"a\\\" & (do shell script \\\"x\\\") & \\\"\""))
        #expect(!script.contains("subject contains \"a\" &"))
        #expect(script.contains("drafts mailbox") && script.hasPrefix(AppleScriptText.separatorPreamble))
        for forbidden in ["send ", "delete ", "make new", "move "] { #expect(!script.contains(forbidden), "\(forbidden)") }
        let multiline = MailDraftPostconditions.script(subjectContains: "one\ntwo")
        #expect(multiline.contains("(\"one\" & linefeed & \"two\")"))
    }

    @Test func theEvaluatorSendsTheScriptForItsSubject() async {
        let apps = FakeAppleEvents()
        apps.queue(record("sam@example.com"))
        _ = await evaluate(apps, subject: "Q4 \"plan\"")
        #expect(apps.sent == [MailDraftPostconditions.script(subjectContains: "Q4 \"plan\"")])
    }
}

@MainActor @Suite struct ToolPostconditionTests {
    let h = ToolHarness()

    private func outputWithoutEvidence() -> AutopilotToolOutput { AutopilotToolOutput(content: "{}") }

    @Test func calendarCreateEventChecksTheEventItMade() async {
        let tool = h.tool("calendar_create_event")
        #expect(tool.supportedPostconditions == ["eventExists"])
        let out = await h.run("calendar_create_event", ["title": "Dinner with Sam", "start": "2026-12-04T20:00:00",
                                                       "end": "2026-12-04T22:00:00", "alarm_minutes_before": [], "notes": .null])
        #expect(!out.isError)
        #expect(out.evidence["id"]?.stringValue == "EVT-1" && out.evidence["title"]?.stringValue == "Dinner with Sam")
        let condition = tool.postcondition(input: [:], output: out)
        #expect(condition == .eventExists(identifier: "EVT-1", title: "Dinner with Sam", start: nil))
        #expect(condition?.isDeterministic == true)
        #expect(tool.postcondition(input: [:], output: outputWithoutEvidence()) == nil)
        #expect(tool.postcondition(input: [:], output: AutopilotToolOutput(content: "", evidence: ["id": ""])) == nil)
        let failed = await h.run("calendar_create_event", ["title": " ", "start": "2026-12-04T20:00:00", "end": "2026-12-04T22:00:00",
                                                          "alarm_minutes_before": [], "notes": .null])
        #expect(failed.isError && tool.postcondition(input: [:], output: failed) == nil)
    }

    @Test func remindersCreateChecksTheReminderItMade() async {
        let tool = h.tool("reminders_create")
        #expect(tool.supportedPostconditions == ["reminderExists"])
        let out = await h.run("reminders_create", ["title": "Email Sam", "due": .null, "alarm_minutes_before_due": .null, "list": .null])
        #expect(!out.isError)
        #expect(tool.postcondition(input: [:], output: out) == .reminderExists(identifier: "REM-1", title: "Email Sam"))
        #expect(tool.postcondition(input: [:], output: outputWithoutEvidence()) == nil)
        #expect(tool.postcondition(input: [:], output: AutopilotToolOutput(content: "", evidence: ["id": .int(3)])) == nil)
    }

    @Test func mailCreateDraftChecksTheDraftBySubjectAndRecipients() async {
        let tool = h.tool("mail_create_draft")
        #expect(tool.supportedPostconditions == ["mailDraftExists"])
        h.apps.queue("4711")
        let out = await h.run("mail_create_draft", ["to": ["sam@example.com", "lee@example.com"], "subject": "Invoice", "body": "Hi",
                                                    "attachments": []])
        #expect(!out.isError)
        #expect(tool.postcondition(input: [:], output: out)
            == .mailDraftExists(recipients: ["sam@example.com", "lee@example.com"], subjectContains: "Invoice", bodyHash: nil))
        #expect(tool.postcondition(input: [:], output: outputWithoutEvidence()) == nil)
        #expect(tool.postcondition(input: [:], output: AutopilotToolOutput(content: "", evidence: ["subject": "", "to": ["a@b.co"]])) == nil)
        // A draft whose evidence names no recipients still checks the subject.
        #expect(tool.postcondition(input: [:], output: AutopilotToolOutput(content: "", evidence: ["subject": "Hi"]))
            == .mailDraftExists(recipients: [], subjectContains: "Hi", bodyHash: nil))
    }

    @Test func filesZipChecksTheArchiveExistsAndIsNotEmpty() async {
        let tool = FilesZipTool(services: FileServices(trash: h.trash, processes: SystemProcessRunner(), search: { _, _, _ in [] }))
        #expect(tool.supportedPostconditions == ["fileExists"])
        let folder = h.area.documents.appendingPathComponent("Project", isDirectory: true)
        h.area.write("notes.txt", in: folder, text: "hello zip")
        let out = await tool.run(input: ["source": .string(folder.path), "destination_folder": .string(h.area.desktop.path), "name": .null],
                                 scope: callContext(h.area.scope, journal: h.journal))
        #expect(!out.isError)
        let zip = h.area.desktop.appendingPathComponent("Project.zip")
        #expect(out.evidence["path"]?.stringValue == zip.path)
        let bytes = out.evidence["bytes"]?.intValue ?? 0
        #expect(bytes > 0)
        #expect(tool.postcondition(input: [:], output: out) == .fileExists(path: zip.path, minSize: bytes, sha256: nil))
        #expect(tool.postcondition(input: [:], output: outputWithoutEvidence()) == nil)
        // An archive of zero reported bytes still has to be at least one byte.
        #expect(tool.postcondition(input: [:], output: AutopilotToolOutput(content: "", evidence: ["path": "/x.zip", "bytes": 0]))
            == .fileExists(path: "/x.zip", minSize: 1, sha256: nil))
        #expect(tool.postcondition(input: [:], output: AutopilotToolOutput(content: "", evidence: ["path": "/x.zip"]))
            == .fileExists(path: "/x.zip", minSize: nil, sha256: nil))
    }

    @Test func filesTrashChecksEveryTrashedPathIsGone() async {
        let tool = h.tool("files_trash")
        #expect(tool.supportedPostconditions == ["fileAbsent"])
        let a = h.area.write("old-a.txt"), b = h.area.write("old-b.txt")
        let out = await h.run("files_trash", ["paths": [.string(a.path), .string(b.path)]])
        #expect(out.evidence["trashed"]?.arrayValue?.compactMap(\.stringValue) == [a.path, b.path])
        #expect(tool.postcondition(input: [:], output: out) == .all([.fileAbsent(path: a.path), .fileAbsent(path: b.path)]))
        #expect(tool.postcondition(input: [:], output: outputWithoutEvidence()) == nil)

        // Nothing trashed (every path refused or missing): nothing to check.
        let none = await h.run("files_trash", ["paths": ["/etc/hosts"]])
        #expect(none.evidence["trashed"]?.arrayValue?.isEmpty == true)
        #expect(tool.postcondition(input: [:], output: none) == nil)
    }

    @Test func theCatalogueToolsWithoutAPostconditionKeepTheDefaults() {
        let withConditions: Set<String> = ["calendar_create_event", "reminders_create", "mail_create_draft", "files_zip", "files_trash",
                                           "files_write_text", "mail_send"]
        for tool in h.tools where !withConditions.contains(tool.name) {
            #expect(tool.postcondition(input: [:], output: AutopilotToolOutput(content: "{}", evidence: ["id": "x", "path": "/x"])) == nil,
                    "\(tool.name)")
            #expect(tool.supportedPostconditions.isEmpty, "\(tool.name)")
        }
    }
}

@MainActor @Suite struct ToolEvaluatorRegistrationTests {
    @Test func startRegistersEvaluatorsForTheKindsOnlyThisTargetCanRead() {
        let h = ToolHarness()
        let context = makeTestContext(settings: h.settings)
        let feature = AutopilotToolsFeature(context: context) { _ in h.dependencies }
        #expect(context.autopilotTools.evaluators.isEmpty)
        feature.start()
        let kinds = context.autopilotTools.evaluators.map(\.kinds)
        #expect(kinds.count == 3)
        let all = kinds.reduce(into: Set<String>()) { $0.formUnion($1) }
        #expect(all == ["eventExists", "reminderExists", "mailDraftExists", "mailInSent"])
        #expect(context.autopilotTools.trustedDirectory != nil)
        #expect(context.autopilotTools.evaluators.contains { $0.kinds.contains("eventExists") })
        #expect(context.autopilotTools.evaluators.contains { $0.kinds.contains("reminderExists") })
        #expect(context.autopilotTools.evaluators.contains { $0.kinds.contains("mailDraftExists") })
        // Starting twice replaces rather than duplicates.
        feature.start()
        #expect(context.autopilotTools.evaluators.count == 3)
    }

    @Test func theRegisteredEvaluatorsReadTheFakeStores() async throws {
        let h = ToolHarness()
        let context = makeTestContext(settings: h.settings)
        let feature = AutopilotToolsFeature(context: context) { _ in h.dependencies }
        feature.start()
        let evaluators = context.autopilotTools.evaluators
        let eventEvaluator = try #require(evaluators.first { $0.kinds.contains("eventExists") })
        // The shared fake calendar has no identifier lookup, so the answer is unknown, never a guess.
        let result = await eventEvaluator.evaluate(.eventExists(identifier: "EVT-1", title: nil, start: nil))
        guard case .unknown = result else { Issue.record("\(result)"); return }
        // A title and start search works against the fake's event list.
        _ = await h.run("calendar_create_event", ["title": "Lunch", "start": "2026-12-03T12:00:00", "end": "2026-12-03T13:00:00",
                                                  "alarm_minutes_before": [], "notes": .null])
        let created = try #require(h.calendar.events.withLock { $0 }.first)
        let found = await eventEvaluator.evaluate(.eventExists(identifier: nil, title: "Lunch", start: created.start))
        guard case .holds = found else { Issue.record("\(found)"); return }
        let mailEvaluator = try #require(evaluators.first { $0.kinds.contains("mailDraftExists") })
        h.apps.queue("sam@example.com\u{1F}\u{1E}")
        let mail = await mailEvaluator.evaluate(.mailDraftExists(recipients: ["sam@example.com"], subjectContains: "Invoice", bodyHash: nil))
        guard case .holds = mail else { Issue.record("\(mail)"); return }
    }
}
