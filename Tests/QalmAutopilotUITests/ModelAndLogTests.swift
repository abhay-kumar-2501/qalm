import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmAutopilotUI

@Suite struct TaskLogTests {
    static let sample = """
    {"type":"instruction","ts":"2026-12-01T10:00:00Z","text":"Move the screenshots"}
    {"type":"plan","text":"3 steps"}
    {"type":"tool_call","ts":"2026-12-01T10:00:02Z","step":1,"intent":"Finding screenshots","tool":"files_search","tier":1,"args":{"kind":"screenshot","folder":"~/Desktop"},"result":"5 hits","is_error":false,"duration_ms":182,"input_tokens":1200,"output_tokens":80,"cost_usd":0.0042,"screenshot":"shots/0001.jpg"}
    {"type":"tool_call","step":2,"intent":"Moving","tool":"files_move","tier":"AX","args":"Move 5 items","result":"NOT_ALLOWED","is_error":true,"screenshots":["shots/0002.jpg","shots/0003.jpg"]}
    {"type":"confirmation","prompt":"Trash 2 files?","details":["a.txt","b.txt"],"answer":"decline","tainted":true}
    not json at all
    {"type":"classification","text":"press Send: outward"}
    {"type":"mystery","message":"something new"}
    {"type":"error","message":"rate limited"}
    """

    @Test func parsesEveryKindAndSkipsGarbage() {
        let entries = TaskLogParser.parse(Data(Self.sample.utf8))
        #expect(entries.map(\.kind) == [.instruction, .plan, .step, .step, .confirmation, .classification, .note, .error])
        let first = entries[2]
        #expect(first.step == 1 && first.tool == "files_search" && first.tier == .directAPI && first.durationMS == 182)
        #expect(first.arguments == "folder: ~/Desktop, kind: screenshot" && first.result == "5 hits")
        #expect(first.inputTokens == 1200 && first.outputTokens == 80 && first.costUSD == 0.0042 && first.screenshots == ["shots/0001.jpg"])
        #expect(first.date != nil && !first.isError)
        let second = entries[3]
        #expect(second.tier == .accessibility && second.isError && second.screenshots == ["shots/0002.jpg", "shots/0003.jpg"])
        let confirmation = entries[4]
        #expect(confirmation.prompt == "Trash 2 files?" && confirmation.details == ["a.txt", "b.txt"] && confirmation.answer == "decline" && confirmation.tainted)
        #expect(entries[6].result == "something new" && entries[7].isError && entries[7].result == "rate limited")
    }

    @Test func screenshotPathsCannotEscapeTheTaskFolder() {
        let location = TaskLogLocation(baseDirectory: URL(fileURLWithPath: "/tmp/qalm-test-base"))
        let id = TaskID(rawValue: "task-1")
        #expect(location.screenshotURL("shots/0001.jpg", for: id)?.path == "/tmp/qalm-test-base/Autopilot/tasks/task-1/shots/0001.jpg")
        #expect(location.screenshotURL("../task-2/log.jsonl", for: id) == nil)
        #expect(location.screenshotURL("/etc/passwd", for: id) == nil)
        #expect(location.screenshotURL("a/../../b", for: id) == nil)
        #expect(location.tasksDirectory.path == "/tmp/qalm-test-base/Autopilot/tasks")
    }

    @Test func loadsALogFromDiskAndOnlyItsTailWhenHuge() throws {
        let base = makeTempDirectory()
        let location = TaskLogLocation(baseDirectory: base)
        let id = TaskID(rawValue: "t1")
        try FileManager.default.createDirectory(at: location.directory(for: id), withIntermediateDirectories: true)
        try Data(Self.sample.utf8).write(to: location.logURL(for: id))
        #expect(location.load(id).count == 8)
        #expect(location.load(TaskID(rawValue: "missing")).isEmpty)
        // A log over 4 MB reads its tail, from a whole line.
        let line = #"{"type":"note","text":"\#(String(repeating: "x", count: 1000))"}"# + "\n"
        try Data(String(repeating: line, count: 6000).utf8).write(to: location.logURL(for: id))
        let tail = location.load(id)
        #expect(tail.count < 6000 && tail.count > 3000 && tail.allSatisfy { $0.kind == .note })
    }

    @Test func thumbnailsAreSmallAndTheScreenshotDataDecodes() throws {
        let base = makeTempDirectory()
        let url = base.appendingPathComponent("shot.png")
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 500, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url)
        let thumb = try #require(Thumbnailer.thumbnail(at: url, maxPixel: 160))
        #expect(max(thumb.width, thumb.height) <= 160 && thumb.width > thumb.height)
        #expect(Thumbnailer.image(from: data, maxPixel: 400) != nil)
        #expect(Thumbnailer.thumbnail(at: base.appendingPathComponent("none.png")) == nil)
        #expect(Thumbnailer.image(from: Data("nope".utf8)) == nil)
    }

    @Test func theExportHasEveryCallConfirmationAndScreenshot() {
        let task = Snap.task(.done(.partial), instruction: "Move the screenshots", summary: "Moved 4 of 5", cost: 0.0421)
        let text = TaskLogExporter.markdown(snapshot: task, entries: TaskLogParser.parse(Data(Self.sample.utf8)))
        for needle in ["Move the screenshots", "Partly done", "$0.042", "Moved 4 of 5", "files_search", "(API)", "(AX)", "shots/0001.jpg", "shots/0003.jpg",
                       "Trash 2 files?", "a.txt", "The task had read untrusted content.", "Answer: decline", "ERROR: NOT_ALLOWED", "rate limited"] {
            #expect(text.contains(needle), "\(needle)")
        }
    }

    @Test func plainTextFormatting() {
        #expect(AutopilotText.cost(0.5) == "$0.500" && AutopilotText.clock(75) == "1:15" && AutopilotText.clock(-3) == "0:00")
        #expect(AutopilotText.duration(0.4) == "0 s" && AutopilotText.duration(59.6) == "1:00" && AutopilotText.duration(90) == "1:30")
        #expect(AutopilotText.stateTitle(.awaitingUser(.outOfScope)) == "Needs you: outside the plan")
        #expect(AutopilotText.stateTitle(.done(.interrupted)) == "Interrupted")
    }
}

@MainActor @Suite struct TaskPanelModelTests {
    private func make(_ tasks: [AutopilotTaskSnapshot] = []) -> (TaskPanelModel, FakeAutopilot, URL) {
        let engine = FakeAutopilot()
        engine.tasks = tasks
        let base = makeTempDirectory()
        return (TaskPanelModel(control: engine, location: TaskLogLocation(baseDirectory: base)), engine, base)
    }

    private func settle(_ model: TaskPanelModel, until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func selectsTheTaskThatNeedsAttentionAndKeepsTheSelectionWhileItExists() {
        let waiting = Snap.task(.awaitingUser(.question), pending: AutopilotPendingRequest(reason: .question, prompt: "?"))
        let old = Snap.task(.done(.succeeded))
        let (model, _, _) = make([waiting, old])
        #expect(model.selectedID == waiting.id)
        model.select(old.id)
        model.apply([waiting, old])
        #expect(model.selectedID == old.id)
        model.apply([waiting])
        #expect(model.selectedID == waiting.id)     // the selected task left the list
        model.apply([])
        #expect(model.selectedID == nil && model.selected == nil && model.sections.isEmpty)
    }

    @Test func startApprovesAndAnEditedInstructionRevisesInstead() {
        let task = Snap.task(.awaitingStart, plan: Snap.simplePlan)
        let (model, engine, _) = make([task])
        model.start(task.id)
        model.drafts[task.id] = "Move the screenshots, but only PNGs"
        model.start(task.id)
        model.drafts[task.id] = task.instruction            // unchanged text is not an edit
        model.start(task.id)
        #expect(engine.calls == [.approve(task.id), .revise(task.id, "Move the screenshots, but only PNGs"), .approve(task.id)])
        #expect(model.drafts[task.id] == nil)
    }

    @Test func discardAndStopCancelTheTaskAndDropTheDraft() {
        let task = Snap.task(.awaitingStart, plan: Snap.simplePlan)
        let (model, engine, _) = make([task])
        model.drafts[task.id] = "edit"
        model.stop(task.id)
        #expect(engine.calls == [.stop(task.id)] && model.drafts[task.id] == nil)
    }

    @Test func spacePausesARunningTaskResumesAPausedOneAndIgnoresTheRest() {
        let running = Snap.task(.running), paused = Snap.task(.paused), waiting = Snap.task(.awaitingUser(.budget))
        let (model, engine, _) = make([running, paused, waiting])
        model.togglePause(running.id)
        model.togglePause(paused.id)
        model.togglePause(waiting.id)
        #expect(engine.calls == [.pause(running.id), .resume(paused.id)])
    }

    @Test func respondRoutesStopsAndAnswers() {
        let task = Snap.task(.awaitingUser(.handover))
        let (model, engine, _) = make([task])
        model.respond(.answer(.approve), to: task.id)
        model.respond(.stopTask, to: task.id)
        model.answer(.choice("Friday 4 Dec"), for: task.id)
        model.undo(task.id)
        #expect(engine.calls == [.answer(.approve, task.id), .stop(task.id), .answer(.choice("Friday 4 Dec"), task.id), .undo(task.id)])
    }

    @Test func theLogOfTheSelectedTaskLoadsAndFollowsNewRounds() async throws {
        let task = Snap.task(.running, plan: Snap.simplePlan, step: 1)
        let (model, _, base) = make([task])
        let location = TaskLogLocation(baseDirectory: base)
        try FileManager.default.createDirectory(at: location.directory(for: task.id), withIntermediateDirectories: true)
        try Data(#"{"type":"tool_call","step":1,"tool":"files_list","result":"ok"}"#.utf8).write(to: location.logURL(for: task.id))
        model.select(task.id)
        await settle(model) { model.entries.count == 1 }
        #expect(model.entries.first?.tool == "files_list")
        let more = #"{"type":"tool_call","step":1,"tool":"files_list","result":"ok"}"# + "\n" + #"{"type":"tool_call","step":2,"tool":"files_move","result":"ok"}"#
        try Data(more.utf8).write(to: location.logURL(for: task.id))
        var next = task
        next.toolRounds = 2
        model.apply([next])
        await settle(model) { model.entries.count == 2 }
        #expect(model.entries.map(\.tool) == ["files_list", "files_move"])
    }

    @Test func exportBuildsMarkdownForAnyTaskInTheList() throws {
        let task = Snap.task(.done(.succeeded), summary: "All moved")
        let (model, _, base) = make([task])
        let location = TaskLogLocation(baseDirectory: base)
        try FileManager.default.createDirectory(at: location.directory(for: task.id), withIntermediateDirectories: true)
        try Data(#"{"type":"tool_call","step":1,"tool":"files_move","result":"moved 5"}"#.utf8).write(to: location.logURL(for: task.id))
        let text = try #require(model.exportText(for: task.id))
        #expect(text.contains("All moved") && text.contains("files_move"))
        #expect(model.exportText(for: TaskID()) == nil)
    }
}

@MainActor @Suite struct SettingsModelTests {
    private func make() -> (AutopilotSettingsModel, SettingsStore) {
        let store = SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"), debounce: .seconds(3600))
        return (AutopilotSettingsModel(settings: store), store)
    }

    @Test func defaultsMatchTheSpec() {
        let (model, _) = make()
        #expect(model.toolRounds == 25 && model.activeMinutes == 5 && model.costCeiling == 0.5 && model.dailyCeiling == 5.0)
        #expect(!model.skipPlanCard && !model.neverSendScreenshots && !model.contactsEnabled && !model.openMailDrafts && !model.firstRunAcknowledged)
        #expect(model.logRetentionDays == 30 && model.logMaxMegabytes == 200 && model.places.isEmpty && model.prices.isEmpty)
        #expect(model.roots.map { URL(fileURLWithPath: $0).lastPathComponent } == ["Desktop", "Documents", "Downloads"])
    }

    @Test func everyChangeIsWrittenThroughToTheStoreTheEngineReads() {
        let (model, store) = make()
        model.skipPlanCard = true
        model.neverSendScreenshots = true
        model.toolRounds = 40
        model.costCeiling = 1.25
        model.contactsEnabled = true
        model.openMailDrafts = true
        #expect(store.get(AutopilotSettingKeys.skipPlanCard) && store.get(AutopilotSettingKeys.neverSendScreenshots))
        #expect(store.get(AutopilotSettingKeys.maxToolRounds) == 40 && store.get(AutopilotSettingKeys.costCeilingUSD) == 1.25)
        #expect(store.get(AutopilotSettingKeys.contactsEnabled) && store.get(AutopilotSettingKeys.openMailDrafts))
        #expect(AutopilotSettingsModel(settings: store).toolRounds == 40)
    }

    @Test func theSettingNamesAreTheOnesTheEngineAndToolsRead() {
        #expect(AutopilotSettingKeys.places.name == "autopilot.places" && AutopilotSettingKeys.contactsEnabled.name == "autopilot.contacts.enabled")
        #expect(AutopilotSettingKeys.openMailDrafts.name == "autopilot.mail.openDrafts" && AutopilotSettingKeys.skipPlanCard.name == "autopilot.skipPlanCard")
        #expect(AutopilotSettingKeys.allowedRoots.name == "autopilot.allowedRoots" && AutopilotSettingKeys.appAccess.name == "autopilot.appAccess")
        #expect(AutopilotSettingKeys.maxToolRounds.name == "autopilot.budget.toolRounds" && AutopilotSettingKeys.neverSendScreenshots.name == "autopilot.neverSendScreenshots")
    }

    @Test func aPlaceEncodesInTheShapeTheToolsTargetReads() throws {
        let data = try JSONEncoder().encode(PlaceEntry(name: "my professor", kind: .contact, target: "ada@uni.edu"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(object == ["name": "my professor", "kind": "contact", "target": "ada@uni.edu"])
        #expect(Set(PlaceEntry.Kind.allCases.map(\.rawValue)) == ["folder", "file", "url", "playlist", "app", "contact"])
    }

    @Test func foldersFollowTheFileRules() throws {
        let home = makeTempDirectory().resolvingSymlinksInPath()
        let (model, _) = make()
        let ok = home.appendingPathComponent("Projects")
        let hidden = home.appendingPathComponent(".ssh")
        let library = home.appendingPathComponent("Library/Mail")
        let app = home.appendingPathComponent("Tool.app")
        for url in [ok, hidden, library, app] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        #expect(model.addRoot(ok, home: home) == nil && model.roots.contains(ok.path))
        #expect(model.addRoot(ok, home: home) == nil && model.roots.filter { $0 == ok.path }.count == 1)
        #expect(model.addRoot(hidden, home: home) != nil && model.addRoot(library, home: home) != nil && model.addRoot(app, home: home) != nil)
        #expect(model.addRoot(home, home: home) != nil)                          // the home folder itself
        #expect(model.addRoot(URL(fileURLWithPath: "/etc"), home: home) != nil)  // outside home
        #expect(model.addRoot(home.appendingPathComponent("missing"), home: home) != nil)
        model.removeRoot(ok.path)
        #expect(!model.roots.contains(ok.path))
        model.resetRoots()
        #expect(model.roots == AutopilotSettingKeys.defaultRoots)
    }

    @Test func appAccessDefaultsOverridesAndTheDenyWarning() {
        let (model, store) = make()
        #expect(AppAccessDefaults.level(for: "com.apple.mail") == .act && AppAccessDefaults.level(for: "com.apple.Terminal") == .launch)
        #expect(AppAccessDefaults.level(for: "com.jetbrains.intellij") == .launch && AppAccessDefaults.level(for: "com.apple.Passwords") == .deny)
        #expect(AppAccessDefaults.level(for: "com.bank.app", category: AppAccessDefaults.financeCategory) == .deny)
        #expect(AppAccessDefaults.level(for: "com.example.unknown") == nil)
        #expect(model.needsWarning("com.apple.Passwords", to: .read) && !model.needsWarning("com.apple.Passwords", to: .deny))
        #expect(!model.needsWarning("com.apple.mail", to: .deny))
        model.setAccess("com.apple.mail", to: .read)
        #expect(store.get(AutopilotSettingKeys.appAccess) == ["com.apple.mail": "read"])
        #expect(model.accessRows.first { $0.bundleID == "com.apple.mail" }?.level == .read && model.accessRows.first { $0.bundleID == "com.apple.mail" }?.isOverride == true)
        model.setAccess("com.apple.mail", to: .act)             // back to the default: no override stored
        #expect(model.access.isEmpty)
        model.setAccess("com.example.new", to: .deny)
        model.resetAccess("com.example.new")
        #expect(model.access.isEmpty)
        #expect(AppAccessLevel.deny < .launch && .launch < .read && .read < .act)
    }

    @Test func placesAreKeyedByNameIgnoringCase() {
        let (model, store) = make()
        model.savePlace(PlaceEntry(name: " Project X ", kind: .folder, target: "/a"))
        model.savePlace(PlaceEntry(name: "project x", kind: .folder, target: "/b"))
        model.savePlace(PlaceEntry(name: "", kind: .file, target: "/c"))
        model.savePlace(PlaceEntry(name: "empty", kind: .file, target: "  "))
        #expect(store.get(AutopilotSettingKeys.places) == [PlaceEntry(name: "project x", kind: .folder, target: "/b")])
        model.removePlace(model.places[0])
        #expect(model.places.isEmpty)
    }

    @Test func pricesRejectNegativesAndReplaceByModel() {
        let (model, _) = make()
        model.savePrice(ModelPrice(model: "m1", inputPerMTok: 5, outputPerMTok: 25))
        model.savePrice(ModelPrice(model: "m1", inputPerMTok: 6, outputPerMTok: 26))
        model.savePrice(ModelPrice(model: "bad", inputPerMTok: -1, outputPerMTok: 1))
        model.savePrice(ModelPrice(model: " ", inputPerMTok: 1, outputPerMTok: 1))
        #expect(model.prices == [ModelPrice(model: "m1", inputPerMTok: 6, outputPerMTok: 26)])
    }

    @Test func theDisclosureSaysWhatLeavesTheMac() {
        #expect(AutopilotDisclosure.text.contains("Anthropic API") && AutopilotDisclosure.text.contains("screenshots"))
        #expect(AutopilotDisclosure.text.contains("never sends email"))
    }
}
