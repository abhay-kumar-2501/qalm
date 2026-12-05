import Foundation
import Synchronization
import Testing
@testable import QalmCore

private struct MoveTool: AutopilotTool {
    let name = "files_move"
    let description = "Move files inside the allowed roots."
    let inputSchema: JSON = ["type": "object", "properties": ["paths": ["type": "array"]],
                             "required": ["paths"], "additionalProperties": false]
    let tier = AutopilotTier.directAPI
    let effect = ToolEffect.localReversible
    func effect(for input: JSON) -> ToolEffect {
        (input["paths"]?.arrayValue?.count ?? 0) > 50 ? .destructive : effect
    }
    func run(input: JSON, scope: AutopilotToolCallContext) async -> AutopilotToolOutput {
        scope.journal.record(.moved(from: URL(fileURLWithPath: "/a"), to: URL(fileURLWithPath: "/b")))
        return AutopilotToolOutput(content: "moved")
    }
}

private final class RecordingJournal: UndoJournaling {
    let entries = Mutex<[UndoEntry]>([])
    func record(_ entry: UndoEntry) { entries.withLock { $0.append(entry) } }
}

@Suite struct AutopilotContractTests {
    @Test func effectClassesAreOrderedAndConfirmationsFixed() {
        #expect(ToolEffect.read < .localReversible && ToolEffect.localReversible < .destructive)
        #expect(ToolEffect.outward < .settings && ToolEffect.settings < .blocked)
        #expect(!ToolEffect.read.needsConfirmation && !ToolEffect.localReversible.needsConfirmation)
        #expect(ToolEffect.destructive.needsConfirmation && ToolEffect.outward.needsConfirmation)
        #expect(ToolEffect.settings.needsConfirmation)
        #expect(AutopilotTier.directAPI < .accessibility && AutopilotTier.vision.chip == "VISION")
    }

    @Test func toolEffectMayRiseForAnInput() async {
        let tool = MoveTool()
        #expect(tool.effect(for: ["paths": .array([])]) == .localReversible)
        #expect(tool.effect(for: ["paths": .array(Array(repeating: "x", count: 60))]) == .destructive)
        #expect(tool.describe(input: [:]) == "files_move")
        #expect(tool.definition["strict"] == true)
        #expect(tool.definition["name"]?.stringValue == "files_move")
        let journal = RecordingJournal()
        let out = await tool.run(input: [:], scope: AutopilotToolCallContext(taskID: TaskID(), scope: AutopilotScope(),
                                                                              journal: journal))
        #expect(out == AutopilotToolOutput(content: "moved"))
        #expect(journal.entries.withLock { $0.count } == 1)
    }

    @MainActor @Test func toolRegistryKeepsOrderAndReplacesByName() {
        let registry = AutopilotToolRegistry()
        registry.register(MoveTool())
        #expect(registry.tools.map(\.name) == ["files_move"])
        registry.register(MoveTool())
        #expect(registry.tools.count == 1)
        #expect(registry.tool(named: "files_move") != nil)
        registry.unregister(name: "files_move")
        #expect(registry.tools.isEmpty)
    }

    @Test func scopeAllowsOnlyInsideTheRoots() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let scope = AutopilotScope(allowedRoots: [home.appendingPathComponent("Desktop"), home.appendingPathComponent("Downloads")])
        #expect(scope.allows(home.appendingPathComponent("Desktop/Screenshots/a.png")))
        #expect(scope.allows(home.appendingPathComponent("Downloads")))
        #expect(!scope.allows(home.appendingPathComponent("Documents/a.txt")))
        #expect(!scope.allows(home.appendingPathComponent("Desktop/.ssh/id")))
        #expect(!scope.allows(home.appendingPathComponent("Desktop/Library/x")))
        #expect(!scope.allows(home.appendingPathComponent("Desktop/Tool.app/Contents")))
        #expect(!scope.allows(home.appendingPathComponent("DesktopOther/a")))
        #expect(!scope.allows(home.appendingPathComponent("Desktop/../Documents/a")))
    }

    @Test func outputHelpersAndToolCallParsing() {
        #expect(AutopilotToolOutput.error("no").isError)
        let call = AutopilotToolCall(id: "1", name: "x", inputJSON: Data(#"{"a":1}"#.utf8))
        #expect(call.input?["a"]?.intValue == 1)
        #expect(AutopilotToolCall(id: "2", name: "x", inputJSON: Data("{oops".utf8)).input == nil)
    }
}

@Suite struct ScriptedAutopilotModelTests {
    let request = AutopilotModelRequest(purpose: .act, system: "s", messages: [["role": "user", "content": "go"]])

    @Test func playsStepsInOrderAndRecordsRequests() async throws {
        let model = ScriptedAutopilotModel([
            .turn(ScriptedAutopilotModel.toolTurn("plan_update", ["steps": .array([])], id: "toolu_1")),
            .respond { req in ScriptedAutopilotModel.textTurn("saw \(req.messages.count)") },
        ])
        let first = try await model.turn(request)
        #expect(first.stopReason == "tool_use")
        #expect(first.toolCalls.map(\.name) == ["plan_update"])
        #expect(first.rawContent.arrayValue?.first?["type"]?.stringValue == "tool_use")
        let second = try await model.turn(request)
        #expect(second.text == "saw 1")
        #expect(model.requests.count == 2)
        await #expect(throws: AutopilotModelError.scriptExhausted) { try await model.turn(request) }
    }

    @Test func loopsWhenAskedAndFailsWhenScripted() async throws {
        let looping = ScriptedAutopilotModel([], whenExhausted: { _ in ScriptedAutopilotModel.toolTurn("files_list", [:]) })
        for _ in 0..<30 { _ = try await looping.turn(request) }
        #expect(looping.requests.count == 30)
        let failing = ScriptedAutopilotModel([.fail(.api(.missingKey))])
        await #expect(throws: AutopilotModelError.api(.missingKey)) { try await failing.turn(request) }
    }

    @Test func hangingStepEndsOnCancel() async {
        let model = ScriptedAutopilotModel([.hang])
        let task = Task { try await model.turn(request) }
        try? await Task.sleep(for: .milliseconds(30))
        let start = Date()
        task.cancel()
        let result = await task.result
        #expect(Date().timeIntervalSince(start) < 0.5)
        if case .success = result { Issue.record("expected cancellation") }
    }
}

@MainActor @Suite struct NoAutopilotTests {
    @Test func submitEndsAtOnceWithAnExplanation() {
        let pilot = NoAutopilot()
        var updates = 0
        let token = pilot.observe { _ in updates += 1 }
        let id = pilot.submit(instruction: "Move my screenshots")
        #expect(pilot.tasks.first?.id == id)
        #expect(pilot.tasks.first?.state == .done(.failed))
        #expect(pilot.tasks.first?.summary?.contains("off") == true)
        #expect(updates == 1)
        #expect(AutopilotTaskState.done(.stopped).isFinished && !AutopilotTaskState.running.isFinished)
        _ = token
    }
}

@MainActor @Suite struct NoticeTests {
    @Test func routesToTheIslandWhenSomethingListens() {
        let activities = ActivityCenter(scheduler: ManualScheduler())
        let center = NoticeCenter(activities: activities)
        var events: [ActivityEvent] = []
        let token = activities.observe { events.append($0) }
        let clicked = Counter()
        center.show(Notice(id: "n", title: "T", message: "M",
                           actions: [Notice.Action(id: "ok", title: "OK") { clicked.value += 1 }]))
        #expect(activities.current.map(\.id) == ["notice.n"])
        #expect(activities.current.first?.kind == .notice)
        activities.current.first?.actions.first?.run()
        #expect(clicked.value == 1)
        #expect(activities.current.isEmpty)   // the action dismissed it
        center.show(Notice(id: "m", title: "T", message: "M"))
        center.dismiss(id: "m")
        #expect(activities.current.isEmpty)
        #expect(events.count == 4)
        _ = token
    }

    @Test func recordingPresenterRunsClicks() {
        let notices = RecordingNoticePresenter()
        let clicked = Counter()
        notices.show(Notice(id: "a", title: "", message: "",
                            actions: [Notice.Action(id: "x", title: "X") { clicked.value += 1 }]))
        notices.click("x", in: "a")
        #expect(clicked.value == 1)
    }

    @Test func contextDefaultsArePresent() {
        let settings = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
        let context = AppContext(hotkeys: HotkeyCenter(settings: settings, systemShortcuts: FakeSystemShortcuts(),
                                                       registrar: FakeRegistrar(), observeWorkspace: false),
                                 settings: settings, secrets: NoSecrets(), permissions: PermissionCenter(),
                                 commandBar: CommandBarController(), confirm: ConfirmationPresenter(),
                                 keystrokes: KeystrokePoster(), pasteboardGuard: PasteboardGuard(),
                                 fileSearch: FileSearch(), power: PowerState(), log: Log(), settingsDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("qalm-test-\(UUID().uuidString)", isDirectory: true))
        #expect(context.sensors is NoSensors)
        #expect(context.activities is ActivityCenter)
        #expect(context.force is NoTrackpadForce)
        #expect(context.verbs is VerbRegistry)
        #expect(context.autopilot is NoAutopilot)
        #expect(context.notices is NoticeCenter)
        #expect(context.autopilotTools.tools.isEmpty)
    }
}

private struct NoSecrets: SecretStoring {
    func read(account: String) throws -> String? { nil }
    func write(_ value: String, account: String) throws {}
    func delete(account: String) throws {}
}
