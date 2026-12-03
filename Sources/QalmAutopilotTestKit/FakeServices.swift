import AppKit
import Foundation
import QalmAutopilotTools
import QalmCore
import Synchronization

// Fakes for the services the tier 1 tools reach the system through (Services.swift and
// PersonalDataTools.swift protocols). Each keeps its state behind a Mutex so the post-condition
// checks of an eval read exactly what the tools changed.

// MARK: EventKit

/// Calendar and Reminders in memory, with deterministic identifiers (`EVT-1`, `REM-1`, `LIST-1`).
public final class FakeEventStore: CalendarStoring, RemindersStoring {
    public struct List: Sendable, Equatable {
        public var id: String
        public var title: String
    }

    public struct State: Sendable {
        public var events: [CalendarEventInfo] = []
        public var lists: [List] = [List(id: "LIST-0", title: "Reminders")]
        public var reminders: [ReminderInfo] = []
        public var createdEvents = 0
    }

    private let state = Mutex(State())
    public init() {}

    public var snapshot: State { state.withLock { $0 } }
    public func seed(event: CalendarEventInfo) { state.withLock { $0.events.append(event) } }

    public func events(from start: Date, to end: Date, matching query: String?) async throws -> [CalendarEventInfo] {
        state.withLock { $0.events }.filter { $0.start >= start && $0.start < end }
            .filter { event in query.map { event.title.localizedCaseInsensitiveContains($0) } ?? true }
    }

    public func createEvent(_ draft: EventDraft) async throws -> CalendarEventInfo {
        state.withLock { s in
            s.createdEvents += 1
            let info = CalendarEventInfo(identifier: "EVT-\(s.createdEvents)", title: draft.title, start: draft.start, end: draft.end,
                                         alarmMinutesBefore: draft.alarmMinutesBefore)
            s.events.append(info)
            return info
        }
    }

    public func event(identifier: String) async throws -> CalendarEventInfo? {
        state.withLock { $0.events.first { $0.identifier == identifier } }
    }

    public func reminders(inList list: String?, includeCompleted: Bool, matching query: String?) async throws -> [ReminderInfo] {
        state.withLock { $0.reminders }.filter { item in
            (list.map { item.listName.caseInsensitiveCompare($0) == .orderedSame } ?? true)
                && (includeCompleted || !item.isCompleted)
                && (query.map { item.title.localizedCaseInsensitiveContains($0) } ?? true)
        }
    }

    public func createList(title: String) async throws -> (identifier: String, title: String) {
        state.withLock { s in
            let id = "LIST-\(s.lists.count)"
            s.lists.append(List(id: id, title: title))
            return (id, title)
        }
    }

    public func createReminder(_ draft: ReminderDraft) async throws -> ReminderInfo {
        try state.withLock { s in
            let listName = draft.listName ?? "Reminders"
            guard s.lists.contains(where: { $0.title.caseInsensitiveCompare(listName) == .orderedSame }) else {
                throw DataAccessError("There is no reminders list called \(listName). Create it first.")
            }
            let info = ReminderInfo(identifier: "REM-\(s.reminders.count + 1)", title: draft.title, due: draft.due, listName: listName)
            s.reminders.append(info)
            return info
        }
    }

    public func reminder(identifier: String) async throws -> ReminderInfo? {
        state.withLock { $0.reminders.first { $0.identifier == identifier } }
    }
}

// MARK: Contacts

public final class FakeContacts: ContactsLooking {
    private let state = Mutex<(people: [ContactInfo], disabled: Bool)>(([], false))
    public init(people: [ContactInfo] = [], disabled: Bool = false) { state.withLock { $0 = (people, disabled) } }

    public func find(name: String) async throws -> [ContactInfo] {
        let s = state.withLock { $0 }
        if s.disabled { throw DataAccessError("Contacts lookup is off. Ask the user for the address.") }
        return s.people.filter { $0.name.localizedCaseInsensitiveContains(name) }
    }

    public func find(email: String) async throws -> [ContactInfo] {
        let s = state.withLock { $0 }
        if s.disabled { return [] }
        return s.people.filter { $0.emails.contains { $0.caseInsensitiveCompare(email) == .orderedSame } }
    }
}

// MARK: Workspace

/// Records every open; nothing is launched and nothing comes to the front.
public final class FakeWorkspace: WorkspaceOpening {
    public struct Opened: Sendable, Equatable {
        public var kind: String
        public var value: String
    }

    private let opened = Mutex<[Opened]>([])
    private let installed: Set<String>
    private let apps: [String: OpenedApp]

    public static let defaultApps: [String: OpenedApp] = [
        "Terminal": OpenedApp(name: "Terminal", bundleID: "com.apple.Terminal"),
        "Safari": OpenedApp(name: "Safari", bundleID: "com.apple.Safari"),
        "Preview": OpenedApp(name: "Preview", bundleID: "com.apple.Preview"),
        "TextEdit": OpenedApp(name: "TextEdit", bundleID: "com.apple.TextEdit"),
        "Visual Studio Code": OpenedApp(name: "Visual Studio Code", bundleID: "com.microsoft.VSCode"),
        "Music": OpenedApp(name: "Music", bundleID: "com.apple.Music"),
    ]

    public init(installed: Set<String> = ["com.apple.Music", "com.apple.Terminal", "com.apple.TextEdit", "com.apple.Preview",
                                          "com.apple.Safari", "com.microsoft.VSCode"],
                apps: [String: OpenedApp] = FakeWorkspace.defaultApps) {
        self.installed = installed
        var byKey = apps
        for app in apps.values { if let id = app.bundleID { byKey[id] = app } }
        self.apps = byKey
    }

    public var log: [Opened] { opened.withLock { $0 } }

    public func openApp(named nameOrBundleID: String) async throws -> OpenedApp {
        guard let app = apps[nameOrBundleID] else { throw AppleEventError(message: "No app named \(nameOrBundleID) is installed.") }
        opened.withLock { $0.append(Opened(kind: "app", value: app.bundleID ?? app.name)) }
        return app
    }

    public func openDocument(_ file: URL, withAppBundleID: String?) async throws {
        opened.withLock { $0.append(Opened(kind: "document", value: file.path + (withAppBundleID.map { " with \($0)" } ?? ""))) }
    }

    public func openURL(_ url: URL) async throws { opened.withLock { $0.append(Opened(kind: "url", value: url.absoluteString)) } }
    public func isInstalled(bundleID: String) -> Bool { installed.contains(bundleID) }

    /// Safari is the only browser; other known apps are not; an unknown app is not found.
    public func handlesWebURLs(bundleID: String) -> Bool? {
        let id = bundleID.lowercased()
        if id == "com.apple.safari" { return true }
        let known = Set(installed.map { $0.lowercased() } + apps.values.compactMap { $0.bundleID?.lowercased() })
        return known.contains(id) ? false : nil
    }

    /// Web pages open in the browser by default; everything else in a non-browser app.
    public func defaultAppHandlesWebURLs(for file: URL) -> Bool? {
        ["html", "htm", "xhtml", "svg", "webarchive"].contains(file.pathExtension.lowercased())
    }
}

// MARK: Processes

/// `ditto -c -k` writes a stand-in zip (a `PK` header and the file list) instead of running the
/// real tool; `shortcuts` is recorded. Every call is kept.
public final class FakeProcesses: ProcessRunning {
    public struct Call: Sendable, Equatable {
        public var executable: String
        public var arguments: [String]
    }

    private let calls = Mutex<[Call]>([])
    public init() {}
    public var log: [Call] { calls.withLock { $0 } }

    public func run(_ executable: String, _ arguments: [String], standardInput: Data?) async throws -> ProcessResult {
        calls.withLock { $0.append(Call(executable: executable, arguments: arguments)) }
        if executable.hasSuffix("/ditto"), arguments.first == "-c", arguments.count >= 2 {
            let source = URL(fileURLWithPath: arguments[arguments.count - 2])
            let target = URL(fileURLWithPath: arguments[arguments.count - 1])
            var listing = "PK\u{03}\u{04}\n"
            for name in ((try? FileManager.default.subpathsOfDirectory(atPath: source.path)) ?? []).sorted() {
                listing += source.lastPathComponent + "/" + name + "\n"
            }
            try Data(listing.utf8).write(to: target)
            return ProcessResult(status: 0)
        }
        return ProcessResult(status: 0, standardOutput: "done")
    }
}

// MARK: This document

public struct FakeFrontmost: FrontmostDocumentLocating {
    public var answer: FrontmostDocument
    public init(_ answer: FrontmostDocument) { self.answer = answer }
    public func document(forPID pid: Int32?) async -> FrontmostDocument { answer }
}

// MARK: Places

/// The named-places list, in memory.
public final class FakePlaces: Sendable {
    private let state: Mutex<[AutopilotPlace]>
    public init(_ places: [AutopilotPlace] = []) { state = Mutex(places) }
    public var all: [AutopilotPlace] { state.withLock { $0 } }
    public func save(_ places: [AutopilotPlace]) { state.withLock { $0 = places } }
}
