import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmAutopilotTools

@MainActor @Suite struct OpenToolTests {
    let h = ToolHarness()

    @Test func theLiveWorkspaceNeverActivates() {
        #expect(SystemWorkspace.openConfiguration.activates == false)
        #expect(SystemWorkspace.openConfiguration.addsToRecentItems == false)
    }

    @Test func appsOpenRefusesPasswordManagersAndSystemSettings() async {
        for app in ["System Settings", "com.apple.systempreferences", "Passwords", "Keychain Access", "1Password"] {
            let out = await h.run("apps_open", ["app": .string(app)])
            #expect(out.isError && out.content.contains("DENIED"), "\(app)")
        }
        #expect(h.workspace.log.isEmpty)
        let ok = await h.run("apps_open", ["app": "Terminal"])
        #expect(!ok.isError && ok.object["activated"] == false)
        #expect(h.workspace.log == [.init(kind: "app", value: "com.apple.Terminal")])
    }

    @Test func documentsOpenStaysInsideTheRoots() async {
        let doc = h.area.write("plan.md", in: h.area.documents)
        let ok = await h.run("documents_open", ["path": .string(doc.path), "app": "com.microsoft.VSCode"])
        #expect(!ok.isError && h.workspace.log == [.init(kind: "document", value: "\(doc.path) with com.microsoft.VSCode")])
        let outside = await h.run("documents_open", ["path": "/etc/hosts", "app": .null])
        #expect(outside.isError && outside.content.contains("NOT_ALLOWED"))
        let denied = await h.run("documents_open", ["path": .string(doc.path), "app": "com.apple.Passwords"])
        #expect(denied.isError)
    }

    @Test func urlsOpenAllowsOnlyPlainWebAddresses() async {
        let ok = await h.run("urls_open", ["url": "https://docs.example.com/team"])
        #expect(!ok.isError)
        for bad in ["file:///etc/hosts", "javascript:alert(1)", "https://user:pw@example.com/", "x-apple.systempreferences:", "https://", "not a url"] {
            let out = await h.run("urls_open", ["url": .string(bad)])
            #expect(out.isError, "\(bad)")
        }
        #expect(h.workspace.log.count == 1)
    }

    @Test func aURLCarryingDataAsksFirst() {
        let tool = h.tool("urls_open")
        #expect(tool.effect(for: ["url": "https://example.com/page"]) == .localReversible)
        #expect(tool.effect(for: ["url": "https://example.com/page?q=secret"]) == .outward)
        #expect(tool.effect(for: ["url": "https://example.com/page#frag"]) == .outward)
    }

    @Test func shortcutsAlwaysAskAndPassInputThroughStandardInput() async {
        let tool = h.tool("shortcuts_run")
        #expect(tool.effect == .outward)
        #expect(tool.describe(input: ["name": "Resize", "input": "hello"]) == "Run the Shortcut \"Resize\" with the input \"hello\"")
        let out = await h.run("shortcuts_run", ["name": "Resize", "input": "hello"])
        #expect(!out.isError && out.untrusted && out.source == "shortcut: Resize")
        let call = h.processes.calls.withLock { $0 }.first
        #expect(call == .init(executable: "/usr/bin/shortcuts", arguments: ["run", "Resize", "--input-path", "-"], input: "hello"))
    }

    @Test func aFailingShortcutReportsItsError() async {
        h.processes.result = ProcessResult(status: 1, standardOutput: "", standardError: "Couldn't find shortcut")
        let out = await h.run("shortcuts_run", ["name": "Nope", "input": .null])
        #expect(out.isError && out.content.contains("Couldn't find shortcut"))
    }
}

@MainActor @Suite struct VerbToolTests {
    let h = ToolHarness()

    private func register(effect: VerbEffect = .benign, feature: FeatureID = .control, id: String = "control.setVolume",
                          recorder: VerbRecorder = VerbRecorder()) -> VerbRecorder {
        h.verbs.register(Verb(
            id: id, title: "Set volume", feature: feature,
            parameters: [VerbParameter(name: "level", title: "Level", kind: .number(0...100)),
                         VerbParameter(name: "note", title: "Note", kind: .text, isRequired: false)],
            effect: { params in (params["level"]?.number ?? 0) > 90 ? .destructive : effect },
            describe: { _ in "Sets the volume" },
            run: { params, context in
                recorder.calls.append((params, context.initiator))
                return .done("Volume \(Int(params["level"]?.number ?? 0))%")
            }))
        return recorder
    }

    @Test func runsAVerbWithTheAutopilotInitiatorAndConvertedParameters() async {
        let recorder = register()
        let taskID = TaskID()
        let out = await h.tool("verb_run").run(input: ["verb": "control.setVolume", "params_json": "{\"level\": 30}"],
                                               scope: callContext(h.area.scope, taskID: taskID))
        #expect(!out.isError && out.object["message"]?.stringValue == "Volume 30%")
        #expect(recorder.calls.count == 1)
        #expect(recorder.calls.first?.0 == ["level": .number(30)])
        #expect(recorder.calls.first?.1 == .autopilot(taskID: taskID))
    }

    @Test func theVerbsOwnClassDecidesWhetherToAsk() {
        _ = register(effect: .benign)
        let tool = h.tool("verb_run")
        #expect(tool.effect(for: ["verb": "control.setVolume", "params_json": "{\"level\": 30}"]) == .localReversible)
        #expect(tool.effect(for: ["verb": "control.setVolume", "params_json": "{\"level\": 95}"]) == .destructive)
        #expect(tool.effect(for: ["verb": "gone.verb", "params_json": "{}"]) == .localReversible)
        let outward = Verb(id: "x.send", title: "Send", feature: .claude, effect: .outward, describe: { _ in "" }, run: { _, _ in .done(nil) })
        h.verbs.register(outward)
        #expect(tool.effect(for: ["verb": "x.send", "params_json": "{}"]) == .outward)
    }

    @Test func offTheMainThreadTheClassIsTheStrictestOne() async {
        _ = register()
        let tool = h.tool("verb_run")
        let effect = await Task.detached { tool.effect(for: ["verb": "control.setVolume", "params_json": "{\"level\": 1}"]) }.value
        #expect(effect == .outward)
    }

    @Test func invalidParametersNeverReachTheVerb() async {
        let recorder = register()
        for json in ["{\"level\": 500}", "{\"level\": \"loud\"}", "{\"volume\": 3}", "{}", "not json", "[1]"] {
            let out = await h.run("verb_run", ["verb": "control.setVolume", "params_json": .string(json)])
            #expect(out.isError, "\(json)")
        }
        #expect(recorder.calls.isEmpty)
    }

    @Test func autopilotAndAutomationVerbsAreOffLimits() async {
        let recorder = register(feature: .autopilot, id: "autopilot.runSaved")
        _ = register(feature: .automations, id: "automations.pause", recorder: recorder)
        let out = await h.run("verb_run", ["verb": "autopilot.runSaved", "params_json": "{\"level\": 1}"])
        #expect(out.isError && recorder.calls.isEmpty)
        let list = await h.run("verbs_list", [:])
        #expect(list.object["verbs"]?.arrayValue?.isEmpty == true)
    }

    @Test func fileParametersAreHeldToTheRoots() async {
        let recorder = VerbRecorder()
        h.verbs.register(Verb(id: "windows.open", title: "Open", feature: .windows,
                              parameters: [VerbParameter(name: "file", title: "File", kind: .file)], effect: .benign,
                              describe: { _ in "" }, run: { params, context in recorder.calls.append((params, context.initiator)); return .done(nil) }))
        let outside = await h.run("verb_run", ["verb": "windows.open", "params_json": "{\"file\": \"/etc/hosts\"}"])
        #expect(outside.isError && recorder.calls.isEmpty)
        let inside = h.area.write("a.txt")
        let ok = await h.run("verb_run", ["verb": "windows.open", "params_json": .string("{\"file\": \"\(inside.path)\"}")])
        #expect(!ok.isError && recorder.calls.count == 1)
    }

    @Test func aFailedVerbBecomesAToolError() async {
        h.verbs.register(Verb(id: "control.keepAwake", title: "Keep awake", feature: .control, effect: .benign,
                              describe: { _ in "" }, run: { _, _ in .failed("battery too low") }))
        let out = await h.run("verb_run", ["verb": "control.keepAwake", "params_json": "{}"])
        #expect(out.isError && out.content.contains("battery too low"))
    }

    @Test func listShowsParametersAndKinds() async {
        _ = register()
        let out = await h.run("verbs_list", [:])
        let verb = out.object["verbs"]?.arrayValue?.first
        #expect(verb?["id"]?.stringValue == "control.setVolume")
        #expect(verb?["parameters"]?.arrayValue?.first?["kind"]?["max"]?.intValue == 100)
    }
}

final class VerbRecorder: @unchecked Sendable {
    var calls: [([String: VerbValue], Initiator)] = []
}

@MainActor @Suite struct PlacesTests {
    let h = ToolHarness()

    @Test func resolvesByExactNameIgnoringCaseAndAccents() {
        let places = [AutopilotPlace(name: "Project X", kind: .folder, target: "/a"), AutopilotPlace(name: "Café notes", kind: .file, target: "/b")]
        #expect(PlaceMatcher.resolve("project x", in: places) == .match(places[0]))
        #expect(PlaceMatcher.resolve("CAFE NOTES", in: places) == .match(places[1]))
        #expect(PlaceMatcher.resolve("the project x folder", in: places) == .match(places[0]))
        #expect(PlaceMatcher.resolve("nothing", in: places) == .unknown)
        #expect(PlaceMatcher.resolve("  ", in: places) == .unknown)
    }

    @Test func ambiguousNamesListTheCandidates() {
        let places = [AutopilotPlace(name: "Team doc", kind: .url, target: "https://a.example"),
                      AutopilotPlace(name: "Team doc 2", kind: .url, target: "https://b.example")]
        if case .ambiguous(let candidates) = PlaceMatcher.resolve("team", in: places) { #expect(candidates.count == 2) } else { Issue.record("expected ambiguous") }
    }

    @Test func rememberingNeedsConfirmationAndPersistsThroughSettings() async {
        let remember = h.tool("places_remember")
        #expect(remember.effect == .settings && remember.effect.needsConfirmation)
        let out = await h.run("places_remember", ["name": "my professor", "kind": "contact", "target": "ada@uni.edu"])
        #expect(!out.isError)
        #expect(h.settings.get(.autopilotPlaces) == [AutopilotPlace(name: "my professor", kind: .contact, target: "ada@uni.edu")])
        let found = await h.run("places_resolve", ["name": "My Professor"])
        #expect(found.object["status"]?.stringValue == "found" && found.object["place"]?["target"]?.stringValue == "ada@uni.edu")
    }

    @Test func rememberingAgainReplacesTheSameName() async {
        _ = await h.run("places_remember", ["name": "focus playlist", "kind": "playlist", "target": "Focus"])
        _ = await h.run("places_remember", ["name": "Focus Playlist", "kind": "playlist", "target": "Deep Work"])
        #expect(h.settings.get(.autopilotPlaces).map(\.target) == ["Deep Work"])
    }

    @Test func rememberRejectsTargetsOutsideTheRulesAndUnknownAnswersAsk() async {
        let folder = await h.run("places_remember", ["name": "x", "kind": "folder", "target": "/etc"])
        let url = await h.run("places_remember", ["name": "x", "kind": "url", "target": "javascript:1"])
        let app = await h.run("places_remember", ["name": "x", "kind": "app", "target": "com.apple.Passwords"])
        let contact = await h.run("places_remember", ["name": "x", "kind": "contact", "target": "not-an-email"])
        #expect(folder.isError && url.isError && app.isError && contact.isError)
        #expect(h.settings.get(.autopilotPlaces).isEmpty)
        let unknown = await h.run("places_resolve", ["name": "my professor"])
        #expect(unknown.object["status"]?.stringValue == "unknown" && unknown.object["next"]?.stringValue?.contains("places_remember") == true)
    }

    @Test func aFolderPlaceReportsWhetherItIsInsideTheRoots() async {
        _ = await h.run("places_remember", ["name": "project x", "kind": "folder", "target": .string(h.area.documents.appendingPathComponent("X").path)])
        let found = await h.run("places_resolve", ["name": "project x"])
        #expect(found.object["place"]?["inside_allowed_folders"] == true)
    }
}
