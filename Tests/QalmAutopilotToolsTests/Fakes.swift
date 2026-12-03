import AppKit
import Foundation
import QalmCore
import Synchronization
@testable import QalmAutopilotTools

// MARK: Temp area

/// A throwaway Desktop, Documents, Downloads and Trash. Nothing in a test touches the user's
/// real folders, Trash, Calendar, Mail or Notes.
final class TempArea: @unchecked Sendable {
    let root: URL
    let desktop: URL, documents: URL, downloads: URL, trashFolder: URL

    init() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-tools-\(UUID().uuidString)", isDirectory: true)
        root = base.resolvingSymlinksInPath()
        desktop = root.appendingPathComponent("Desktop", isDirectory: true)
        documents = root.appendingPathComponent("Documents", isDirectory: true)
        downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        trashFolder = root.appendingPathComponent("TrashBin", isDirectory: true)
        for url in [desktop, documents, downloads, trashFolder] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    var scope: AutopilotScope {
        AutopilotScope(apps: [], folders: [], maxEffect: .destructive, allowedRoots: [desktop, documents, downloads])
    }

    @discardableResult
    func write(_ name: String, in folder: URL? = nil, text: String = "x") -> URL {
        let url = (folder ?? desktop).appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
        return url
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }
}

/// A Trash inside the temp area.
final class TempTrash: TrashService {
    let folder: URL
    let trashed = Mutex<[URL]>([])
    init(folder: URL) { self.folder = folder }
    func directory(for url: URL) -> URL? { folder }

    func trash(_ url: URL) throws -> URL {
        let target = UniqueName.url(for: folder.appendingPathComponent(url.lastPathComponent))
        try FileManager.default.moveItem(at: url, to: target)
        trashed.withLock { $0.append(url) }
        return target
    }
}

final class RecordingJournal: UndoJournaling {
    let entries = Mutex<[UndoEntry]>([])
    func record(_ entry: UndoEntry) { entries.withLock { $0.append(entry) } }
    var all: [UndoEntry] { entries.withLock { $0 } }
}

func callContext(_ scope: AutopilotScope, journal: RecordingJournal = RecordingJournal(), taskID: TaskID = TaskID(),
                 originApp: AutopilotTaskOrigin? = nil) -> AutopilotToolCallContext {
    AutopilotToolCallContext(taskID: taskID, scope: scope, journal: journal, originApp: originApp)
}

// MARK: Fakes

final class FakeCalendar: CalendarStoring {
    let events = Mutex<[CalendarEventInfo]>([])
    let created = Mutex<[EventDraft]>([])
    let failure = Mutex<DataAccessError?>(nil)

    func events(from start: Date, to end: Date, matching query: String?) async throws -> [CalendarEventInfo] {
        if let error = failure.withLock({ $0 }) { throw error }
        return events.withLock { $0 }.filter { $0.start >= start && $0.start < end }
            .filter { event in query.map { event.title.localizedCaseInsensitiveContains($0) } ?? true }
    }

    func createEvent(_ draft: EventDraft) async throws -> CalendarEventInfo {
        if let error = failure.withLock({ $0 }) { throw error }
        created.withLock { $0.append(draft) }
        let info = CalendarEventInfo(identifier: "EVT-\(created.withLock { $0.count })", title: draft.title, start: draft.start,
                                     end: draft.end, alarmMinutesBefore: draft.alarmMinutesBefore)
        events.withLock { $0.append(info) }
        return info
    }
}

final class FakeReminders: RemindersStoring {
    struct State { var lists: [(id: String, title: String)] = [("LIST-0", "Reminders")]; var items: [ReminderInfo] = [] }
    let state = Mutex(State())

    func reminders(inList list: String?, includeCompleted: Bool, matching query: String?) async throws -> [ReminderInfo] {
        state.withLock { $0.items }.filter { item in
            (list.map { item.listName.caseInsensitiveCompare($0) == .orderedSame } ?? true)
                && (includeCompleted || !item.isCompleted)
                && (query.map { item.title.localizedCaseInsensitiveContains($0) } ?? true)
        }
    }

    func createList(title: String) async throws -> (identifier: String, title: String) {
        state.withLock { s in
            let id = "LIST-\(s.lists.count)"
            s.lists.append((id, title))
            return (id, title)
        }
    }

    func createReminder(_ draft: ReminderDraft) async throws -> ReminderInfo {
        try state.withLock { s in
            let listName = draft.listName ?? "Reminders"
            guard s.lists.contains(where: { $0.title.caseInsensitiveCompare(listName) == .orderedSame }) else {
                throw DataAccessError("There is no reminders list called \(listName). Create it first.")
            }
            let info = ReminderInfo(identifier: "REM-\(s.items.count + 1)", title: draft.title, due: draft.due, listName: listName)
            s.items.append(info)
            return info
        }
    }
}

final class FakeContacts: ContactsLooking {
    private let state = Mutex<(people: [ContactInfo], disabled: Bool)>(([], false))
    var people: [ContactInfo] {
        get { state.withLock { $0.people } }
        set { state.withLock { $0.people = newValue } }
    }
    var disabled: Bool {
        get { state.withLock { $0.disabled } }
        set { state.withLock { $0.disabled = newValue } }
    }
    func find(name: String) async throws -> [ContactInfo] {
        if disabled { throw DataAccessError("Contacts lookup is off. Ask the user for the address.") }
        return people.filter { $0.name.localizedCaseInsensitiveContains(name) }
    }
}

/// Records every script and answers from a queue (or a closure keyed on the script text).
final class FakeAppleEvents: AppleEventRunning {
    let scripts = Mutex<[String]>([])
    let replies = Mutex<[Result<String, AppleEventError>]>([])
    let responder = Mutex<(@Sendable (String) -> Result<String, AppleEventError>)?>(nil)

    func queue(_ text: String) { replies.withLock { $0.append(.success(text)) } }
    func queueFailure(_ error: AppleEventError) { replies.withLock { $0.append(.failure(error)) } }

    func run(_ script: String) async throws -> String {
        scripts.withLock { $0.append(script) }
        if let responder = responder.withLock({ $0 }) { return try responder(script).get() }
        let next: Result<String, AppleEventError>? = replies.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        return try (next ?? .success("")).get()
    }

    var sent: [String] { scripts.withLock { $0 } }
}

final class FakeWorkspace: WorkspaceOpening {
    struct Opened: Equatable { var kind: String; var value: String }
    let opened = Mutex<[Opened]>([])
    let installed = Mutex<Set<String>>(["com.apple.Music", "com.apple.Terminal", "com.apple.TextEdit"])
    let known = Mutex<[String: OpenedApp]>([
        "Terminal": OpenedApp(name: "Terminal", bundleID: "com.apple.Terminal"),
        "com.apple.Terminal": OpenedApp(name: "Terminal", bundleID: "com.apple.Terminal"),
        "Visual Studio Code": OpenedApp(name: "Visual Studio Code", bundleID: "com.microsoft.VSCode"),
        "Safari": OpenedApp(name: "Safari", bundleID: "com.apple.Safari"),
    ])

    func openApp(named nameOrBundleID: String) async throws -> OpenedApp {
        guard let app = known.withLock({ $0[nameOrBundleID] }) else { throw AppleEventError(message: "No app named \(nameOrBundleID) is installed.") }
        opened.withLock { $0.append(Opened(kind: "app", value: app.bundleID ?? app.name)) }
        return app
    }

    func openDocument(_ file: URL, withAppBundleID: String?) async throws {
        opened.withLock { $0.append(Opened(kind: "document", value: file.path + (withAppBundleID.map { " with \($0)" } ?? ""))) }
    }

    func openURL(_ url: URL) async throws { opened.withLock { $0.append(Opened(kind: "url", value: url.absoluteString)) } }
    func isInstalled(bundleID: String) -> Bool { installed.withLock { $0.contains(bundleID) } }
    /// Bundle IDs (lowercased) whose Info.plist declares http/https; other known apps do not.
    let webBrowsers = Mutex<Set<String>>(["com.apple.safari"])
    /// Extensions whose default app is a browser.
    let browserDefaultExtensions = Mutex<Set<String>>([])
    func handlesWebURLs(bundleID: String) -> Bool? {
        let id = bundleID.lowercased()
        if webBrowsers.withLock({ $0.contains(id) }) { return true }
        let resolvable = installed.withLock { Set($0.map { $0.lowercased() }) }
            .union(known.withLock { Set($0.values.compactMap { $0.bundleID?.lowercased() }) })
        return resolvable.contains(id) ? false : nil
    }
    func defaultAppHandlesWebURLs(for file: URL) -> Bool? {
        browserDefaultExtensions.withLock { $0.contains(file.pathExtension.lowercased()) }
    }
    var log: [Opened] { opened.withLock { $0 } }
}

final class FakeProcesses: ProcessRunning {
    struct Call: Equatable { var executable: String; var arguments: [String]; var input: String? }
    let calls = Mutex<[Call]>([])
    private let stored = Mutex(ProcessResult(status: 0, standardOutput: "done"))
    var result: ProcessResult {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }

    func run(_ executable: String, _ arguments: [String], standardInput: Data?) async throws -> ProcessResult {
        calls.withLock { $0.append(Call(executable: executable, arguments: arguments, input: standardInput.map { String(decoding: $0, as: UTF8.self) })) }
        return result
    }
}

struct FakeFrontmost: FrontmostDocumentLocating {
    var answer: FrontmostDocument
    var asked = AskedPIDs()
    func document(forPID pid: Int32?) async -> FrontmostDocument {
        asked.record(pid)
        return answer
    }
}

/// The pid each lookup asked for (nil: the frontmost app).
final class AskedPIDs: Sendable {
    private let state = Mutex<[Int32?]>([])
    func record(_ pid: Int32?) { state.withLock { $0.append(pid) } }
    var all: [Int32?] { state.withLock { $0 } }
}

@MainActor final class StubSearch {
    var hits: [FileHit] = []
    private(set) var predicates: [String] = []
    func record(_ predicate: String) { predicates.append(predicate) }
}

// MARK: Parsing results

extension AutopilotToolOutput {
    /// The content parsed as a JSON object.
    var object: JSON { (try? JSON.parse(content)) ?? .null }
}

/// Everything the catalogue needs, faked, in one place.
@MainActor final class ToolHarness {
    let area = TempArea()
    let calendar = FakeCalendar()
    let reminders = FakeReminders()
    let contacts = FakeContacts()
    let apps = FakeAppleEvents()
    let workspace = FakeWorkspace()
    let processes = FakeProcesses()
    let journal = RecordingJournal()
    let verbs = VerbRegistry()
    let settings: SettingsStore
    let trash: TempTrash
    var searchHits: [FileHit] = []
    var searchPredicates: [String] = []
    var frontmost: FrontmostDocument = .none(reason: "none")
    let frontmostAsked = AskedPIDs()
    var registry = AutopilotToolRegistry()
    private var realProcesses = false

    func useRealProcesses() { realProcesses = true }

    init() {
        settings = SettingsStore(fileURL: area.root.appendingPathComponent("settings.json"), debounce: .seconds(3600))
        trash = TempTrash(folder: area.trashFolder)
    }

    var dependencies: ToolDependencies {
        let hits = self
        return ToolDependencies(
            calendar: calendar, reminders: reminders, contacts: contacts, appleEvents: apps, workspace: workspace,
            processes: realProcesses ? SystemProcessRunner() : processes, trash: trash,
            search: { predicate, _, limit in await hits.search(predicate, limit) },
            frontmost: FakeFrontmost(answer: frontmost, asked: frontmostAsked), verbs: VerbBridge(verbs),
            places: PlacesAccess(all: { [settings] in await MainActor.run { settings.get(.autopilotPlaces) } },
                                 save: { [settings] places in await MainActor.run { settings.set(.autopilotPlaces, places) } }),
            mailDrafts: .saveOnly)
    }

    private func search(_ predicate: String, _ limit: Int) -> [FileHit] {
        searchPredicates.append(predicate)
        return Array(searchHits.prefix(limit))
    }

    var tools: [any AutopilotTool] { ToolCatalog.tools(dependencies) }

    func tool(_ name: String) -> any AutopilotTool {
        guard let tool = tools.first(where: { $0.name == name }) else { fatalError("no tool \(name)") }
        return tool
    }

    func run(_ name: String, _ input: JSON) async -> AutopilotToolOutput {
        await tool(name).run(input: input, scope: callContext(area.scope, journal: journal))
    }
}
