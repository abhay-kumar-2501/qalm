import Foundation
import QalmCore

// `previewLines(input:)` (Core `AutopilotTool`): the exact content a confirmation shows, one line
// each (10A.5, C17: destructive and outward confirmations show exactly what will happen or be
// sent). `describe(input:)` stays the one-sentence summary for the plan card and the log.

enum PreviewText {
    /// At most this many item lines; the rest is counted.
    static let maxItems = 60

    static func path(_ raw: String) -> String {
        ToolText.shortPath(URL(fileURLWithPath: (raw as NSString).expandingTildeInPath).standardizedFileURL)
    }

    static func capped(_ lines: [String]) -> [String] {
        guard lines.count > maxItems else { return lines }
        return Array(lines.prefix(maxItems)) + ["…and \(lines.count - maxItems) more"]
    }

    static func attachments(_ paths: [String]) -> [String] {
        paths.isEmpty ? [] : ["Attachments: " + paths.map(path).joined(separator: ", ")]
    }

    static func optional(_ label: String, _ value: String?) -> [String] {
        value.map { ["\(label): \($0)"] } ?? []
    }
}

// MARK: Mail, Messages, Notes

extension MailCreateDraftTool {
    func previewLines(input: JSON) -> [String] {
        let args = ToolArgs(input)
        return ["New Mail draft (saved, not sent)",
                "To: " + args.strings("to").joined(separator: ", "),
                "Subject: " + (args.string("subject") ?? ""),
                "Body: " + (args.rawString("body") ?? "")]
            + PreviewText.attachments(args.strings("attachments"))
    }
}

extension MailCreateReplyDraftTool {
    func previewLines(input: JSON) -> [String] {
        let args = ToolArgs(input)
        return ["Reply draft to message \(args.string("message_id") ?? "?") in Mail, addressed to the sender's own address (checked in Mail; a different Reply-To is refused; saved, not sent)",
                "Body: " + (args.rawString("body") ?? "")]
            + PreviewText.attachments(args.strings("attachments"))
    }
}

extension MessagesCreateDraftTool {
    func previewLines(input: JSON) -> [String] {
        let args = ToolArgs(input)
        return ["Message prepared in Messages (you press Send yourself)",
                "To: " + (args.string("to") ?? ""),
                "Text: " + (args.rawString("body") ?? "")]
    }
}

extension NotesCreateTool {
    func previewLines(input: JSON) -> [String] {
        let args = ToolArgs(input)
        return ["New note in Notes",
                "Title: " + (args.string("title") ?? "")]
            + PreviewText.optional("Folder", args.string("folder"))
            + ["Body: " + (args.rawString("body") ?? "")]
    }
}

// MARK: Calendar and Reminders

extension CalendarCreateEventTool {
    func previewLines(input: JSON) -> [String] {
        let args = ToolArgs(input)
        let alarms: [String] = args.ints("alarm_minutes_before").map { Self.words($0) + " before" }
        var lines: [String] = ["New calendar event (no invitees; nothing is shared)"]
        lines.append("Title: " + (args.string("title") ?? ""))
        lines.append("Starts: " + (args.string("start") ?? ""))
        lines.append("Ends: " + (args.string("end") ?? ""))
        if !alarms.isEmpty { lines.append("Alarms: " + alarms.joined(separator: ", ")) }
        return lines + PreviewText.optional("Notes", args.rawString("notes"))
    }
}

extension RemindersCreateListTool {
    func previewLines(input: JSON) -> [String] {
        ["New reminders list: " + (ToolArgs(input).string("title") ?? "")]
    }
}

extension RemindersCreateTool {
    func previewLines(input: JSON) -> [String] {
        let args = ToolArgs(input)
        return ["New reminder: " + (args.string("title") ?? "")]
            + PreviewText.optional("List", args.string("list"))
            + PreviewText.optional("Due", args.string("due"))
            + (args.int("alarm_minutes_before_due").map { ["Alarm: " + CalendarCreateEventTool.words($0) + " before"] } ?? [])
    }
}

// MARK: Files

extension FilesMakeFolderTool {
    func previewLines(input: JSON) -> [String] {
        PreviewText.capped(ToolArgs(input).strings("paths").map { "New folder: " + PreviewText.path($0) })
    }
}

extension FilesMoveTool {
    func previewLines(input: JSON) -> [String] {
        PreviewText.capped(ToolArgs(input).objects("moves").map { move in
            let args = ToolArgs(move)
            return "Move " + PreviewText.path(args.string("source") ?? "?") + " → " + PreviewText.path(args.string("destination_folder") ?? "?") + "/"
        })
    }
}

extension FilesRenameTool {
    func previewLines(input: JSON) -> [String] {
        PreviewText.capped(ToolArgs(input).objects("renames").map { rename in
            let args = ToolArgs(rename)
            return "Rename " + PreviewText.path(args.string("path") ?? "?") + " → " + (args.string("new_name") ?? "?")
        })
    }
}

extension FilesCopyTool {
    func previewLines(input: JSON) -> [String] {
        PreviewText.capped(ToolArgs(input).objects("copies").map { copy in
            let args = ToolArgs(copy)
            return "Copy " + PreviewText.path(args.string("source") ?? "?") + " → " + PreviewText.path(args.string("destination_folder") ?? "?") + "/"
        })
    }
}

extension FilesZipTool {
    func previewLines(input: JSON) -> [String] {
        let args = ToolArgs(input)
        return ["Compress " + PreviewText.path(args.string("source") ?? "?"),
                "Into " + PreviewText.path(args.string("destination_folder") ?? "?") + "/" + (args.string("name") ?? "(the source's name).zip")]
    }
}

extension FilesTrashTool {
    func previewLines(input: JSON) -> [String] {
        PreviewText.capped(ToolArgs(input).strings("paths").map { "To the Trash: " + PreviewText.path($0) })
    }
}

// MARK: Opening and running

extension DocumentsOpenTool {
    func previewLines(input: JSON) -> [String] {
        let args = ToolArgs(input)
        return ["Open " + PreviewText.path(args.string("path") ?? "?")] + PreviewText.optional("With", args.string("app"))
    }
}

extension URLsOpenTool {
    /// The whole address, query included: a query can carry data off the Mac (10A.5).
    func previewLines(input: JSON) -> [String] {
        ["Open this address in the background: " + (ToolArgs(input).string("url") ?? "")]
    }
}

extension ShortcutsRunTool {
    func previewLines(input: JSON) -> [String] {
        let args = ToolArgs(input)
        return ["Run the Shortcut: " + (args.string("name") ?? ""),
                "Input: " + (args.rawString("input") ?? "(none)")]
    }
}

extension PlacesRememberTool {
    func previewLines(input: JSON) -> [String] {
        let args = ToolArgs(input)
        return ["Remember the name: " + (args.string("name") ?? ""),
                "As: " + (args.string("kind").flatMap(AutopilotPlace.Kind.init(rawValue:))?.title ?? args.string("kind") ?? ""),
                "Pointing to: " + (args.string("target") ?? "")]
    }
}

extension VerbRunTool {
    func previewLines(input: JSON) -> [String] {
        let args = ToolArgs(input)
        let id = args.string("verb") ?? "?"
        let title: String? = bridge.onMainThread { bridge.verb(id)?.title } ?? nil
        let params = (try? JSON.parse(args.string("params_json") ?? "{}"))?.objectValue ?? [:]
        return ["Action: \(title.map { "\($0) (\(id))" } ?? id)"]
            + params.keys.sorted().map { "\($0) = \(params[$0]?.stringValue ?? params[$0]?.encodedString ?? "")" }
    }
}
