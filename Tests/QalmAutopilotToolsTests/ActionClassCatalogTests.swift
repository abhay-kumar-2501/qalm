import Foundation
import QalmCore
import Testing
@testable import QalmAutopilotTools

/// Every registered tool names an action class (PRD 8.2), so a grant can attach to it and the
/// engine never falls back to a guess for a shipped tool.
@MainActor @Suite struct ActionClassCatalogTests {
    let h = ToolHarness()

    static let expected: [String: ActionClass] = [
        "calendar_find": .readLocal, "calendar_create_event": .writeLocal,
        "reminders_find": .readLocal, "reminders_create_list": .writeLocal, "reminders_create": .writeLocal,
        "files_list": .readLocal, "files_search": .readLocal, "files_stat": .readLocal, "files_read_text": .readLocal,
        "files_make_folder": .writeLocal, "files_move": .writeLocal, "files_rename": .writeLocal,
        "files_copy": .writeLocal, "files_zip": .writeLocal, "files_trash": .deleteTrash, "files_write_text": .writeLocal,
        "apps_open": .writeLocal, "documents_open": .writeLocal, "urls_open": .readWeb,
        "finder_selection": .readLocal, "frontmost_document": .readLocal,
        "mail_find": .readLocal, "mail_create_draft": .writeLocal, "mail_create_reply_draft": .writeLocal,
        "mail_read_thread": .readLocal, "mail_send": .sendEmail,
        "messages_create_draft": .writeLocal, "notes_create": .writeLocal,
        "safari_tabs": .readLocal, "safari_tab_text": .readWeb,
        "music_play_playlist": .writeLocal, "music_pause": .writeLocal,
        "verbs_list": .readLocal, "verb_run": .writeLocal, "shortcuts_run": .runShortcut,
        "contacts_find": .readLocal, "places_resolve": .readLocal, "places_remember": .memoryWrite,
    ]

    @Test func everyToolHasAnActionClassForAnEmptyInput() {
        for tool in h.tools {
            #expect(tool.actionClass(for: [:]) != nil, "\(tool.name)")
        }
    }

    @Test func everyToolHasAnActionClassForASampleInput() {
        let sample: JSON = ["path": "/tmp/x", "paths": ["/tmp/x"], "url": "https://example.com/", "name": "x", "verb": "control.setVolume",
                            "params_json": "{}", "query": "x", "app": "Mail", "text": "x"]
        for tool in h.tools {
            #expect(tool.actionClass(for: sample) != nil, "\(tool.name)")
        }
    }

    @Test func everyToolIsCoveredByTheExpectedTable() {
        #expect(Set(Self.expected.keys) == Set(h.tools.map(\.name)))
    }

    @Test func eachToolHasTheClassOfTheSpecTable() {
        for tool in h.tools { #expect(tool.actionClass(for: [:]) == Self.expected[tool.name], "\(tool.name)") }
    }

    @Test func theTrashIsDeleteTrash() {
        #expect(h.tool("files_trash").actionClass(for: [:]) == .deleteTrash)
        #expect(h.tool("files_trash").actionClass(for: ["paths": ["/tmp/a", "/tmp/b"]]) == .deleteTrash)
    }

    @Test func runningAShortcutIsRunShortcut() {
        #expect(h.tool("shortcuts_run").actionClass(for: ["name": "Log Water", "input": .null]) == .runShortcut)
    }

    @Test func rememberingAPlaceIsMemoryWriteAndNeverGrantable() {
        let cls = h.tool("places_remember").actionClass(for: [:])
        #expect(cls == .memoryWrite)
        #expect(cls?.grantability == .never)
    }

    @Test func readToolsDeclareAReadClass() {
        for tool in h.tools where tool.effect == .read {
            let cls = tool.actionClass(for: [:])
            #expect(cls == .readLocal || cls == .readWeb, "\(tool.name)")
        }
    }

    @Test func noShippedToolDeclaresAClassThatCanNeverBeGranted() {
        // Only places_remember is allowed a never-grantable class: it asks every time, by design.
        for tool in h.tools where tool.name != "places_remember" {
            #expect(tool.actionClass(for: [:])?.grantability != .never, "\(tool.name)")
        }
    }

    @Test func noToolDeclaresAPurchaseOrSecretClass() {
        for tool in h.tools {
            let cls = tool.actionClass(for: [:])
            #expect(cls != .purchaseCommit && cls != .secretEntry, "\(tool.name)")
        }
    }

    @Test func aChangingToolClassIsNotLowerThanItsEffectImplies() {
        // A read class on a changing tool would hide the change from the grant table.
        for tool in h.tools where tool.effect >= .localReversible {
            let cls = tool.actionClass(for: [:])
            #expect(cls != .readLocal && cls != .readWeb || tool.name == "urls_open", "\(tool.name)")
        }
    }

    @Test func theDestructiveToolIsTheTrashOnly() {
        #expect(h.tools.filter { $0.effect == .destructive }.map(\.name) == ["files_trash"])
    }

    @Test func openingAURLThatCarriesDataIsOutwardWhileItsClassIsARead() {
        // The engine raises the class (ActionClassifier: read.web raised to outward with data is network.fetch).
        let tool = h.tool("urls_open")
        let plain: JSON = ["url": "https://example.com/page"]
        let data: JSON = ["url": "https://example.com/page?secret=1"]
        #expect(tool.effect(for: plain) < .outward)
        #expect(tool.effect(for: data) == .outward)
        #expect(tool.actionClass(for: data) == .readWeb)
    }

    @Test func anUnknownVerbIsJudgedByAtLeastItsBaseEffect() {
        let tool = h.tool("verb_run")
        #expect(tool.effect(for: ["verb": "no.such.verb", "params_json": "{}"]) >= .localReversible)
        #expect(tool.actionClass(for: ["verb": "no.such.verb", "params_json": "{}"]) != nil)
    }

    @Test func sendingShortcutsAndTheTrashAreTheGrantableShippedClasses() {
        let grantable = h.tools.filter { $0.actionClass(for: [:])?.isGrantable == true }.map(\.name).sorted()
        #expect(grantable == ["files_trash", "mail_send", "shortcuts_run"])
    }
}
