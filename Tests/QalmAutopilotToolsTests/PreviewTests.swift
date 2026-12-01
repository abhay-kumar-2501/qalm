import Foundation
import QalmCore
import Testing
@testable import QalmAutopilotTools

/// C17: confirmations show the exact content of an outward or destructive call.
@MainActor @Suite struct PreviewTests {
    let h = ToolHarness()

    @Test func aMailDraftShowsEveryRecipientTheSubjectAndTheWholeBody() {
        let body = String(repeating: "All the words. ", count: 40) + "\nSecond line."
        let lines = h.tool("mail_create_draft").previewLines(input: [
            "to": ["ada@uni.edu", "sam@example.com"], "subject": "Invoice", "body": .string(body), "attachments": ["/tmp/a.pdf"],
        ])
        #expect(lines.contains("To: ada@uni.edu, sam@example.com"))
        #expect(lines.contains("Subject: Invoice"))
        #expect(lines.contains("Body: " + body))                // not truncated, unlike describe(input:)
        #expect(lines.contains("Attachments: /tmp/a.pdf"))
    }

    @Test func messagesRepliesNotesEventsAndRemindersShowTheirContent() {
        #expect(h.tool("messages_create_draft").previewLines(input: ["to": "+44 7700 900000", "body": "On my way"])
            .contains("Text: On my way"))
        #expect(h.tool("mail_create_reply_draft").previewLines(input: ["message_id": "42", "body": "Thanks!", "attachments": []])
            .contains("Body: Thanks!"))
        #expect(h.tool("notes_create").previewLines(input: ["title": "Tabs", "body": "## A\n- one", "folder": .null])
            == ["New note in Notes", "Title: Tabs", "Body: ## A\n- one"])
        let event = h.tool("calendar_create_event").previewLines(input: [
            "title": "Dinner with Sam", "start": "2026-12-04T20:00:00", "end": "2026-12-04T22:00:00",
            "alarm_minutes_before": [60], "notes": .null,
        ])
        #expect(event.contains("Title: Dinner with Sam") && event.contains("Starts: 2026-12-04T20:00:00") && event.contains("Alarms: 1 hour before"))
        #expect(h.tool("reminders_create").previewLines(input: ["title": "Submit", "due": "2026-12-07", "alarm_minutes_before_due": .null, "list": "School"])
            == ["New reminder: Submit", "List: School", "Due: 2026-12-07"])
    }

    @Test func fileChangesListEverySourceAndDestination() {
        let moves: [JSON] = (1...3).map { ["source": .string("/tmp/s\($0).png"), "destination_folder": "/tmp/Shots"] }
        #expect(h.tool("files_move").previewLines(input: ["moves": .array(moves)])
            == ["Move /tmp/s1.png → /tmp/Shots/", "Move /tmp/s2.png → /tmp/Shots/", "Move /tmp/s3.png → /tmp/Shots/"])
        #expect(h.tool("files_rename").previewLines(input: ["renames": [["path": "/tmp/a.pdf", "new_name": "Invoice.pdf"]]])
            == ["Rename /tmp/a.pdf → Invoice.pdf"])
        #expect(h.tool("files_trash").previewLines(input: ["paths": ["/tmp/a.txt", "/tmp/b.txt"]])
            == ["To the Trash: /tmp/a.txt", "To the Trash: /tmp/b.txt"])
        let many: [JSON] = (1...70).map { .string("/tmp/f\($0)") }
        let capped = h.tool("files_trash").previewLines(input: ["paths": .array(many)])
        #expect(capped.count == 61 && capped.last == "…and 10 more")
    }

    @Test func shortcutsAndAddressesShowTheExactInput() {
        #expect(h.tool("shortcuts_run").previewLines(input: ["name": "Post", "input": "Hello\nworld"])
            == ["Run the Shortcut: Post", "Input: Hello\nworld"])
        #expect(h.tool("urls_open").previewLines(input: ["url": "https://example.com/?q=secret"])
            == ["Open this address in the background: https://example.com/?q=secret"])
        #expect(h.tool("places_remember").previewLines(input: ["name": "my professor", "kind": "contact", "target": "ada@uni.edu"])
            == ["Remember the name: my professor", "As: Person (email)", "Pointing to: ada@uni.edu"])
    }

    @Test func readToolsFallBackToTheirDescription() {
        let input: JSON = ["folder": "/tmp", "limit": .null]
        #expect(h.tool("files_list").previewLines(input: input) == [h.tool("files_list").describe(input: input)])
    }
}
