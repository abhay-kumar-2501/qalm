import AppKit
import Foundation
import Observation
import QalmCore
import Testing
@testable import QalmAutopilotUI

@Suite struct TaskLogTests {
    /// Typed rows as the engine hands them over through `stepLog(for:)`.
    static let sample: [AutopilotStepLogEntry] = [
        AutopilotStepLogEntry(id: 0, kind: .instruction, result: "Move the screenshots"),
        AutopilotStepLogEntry(id: 1, kind: .plan, result: "A plan of 3 steps", details: ["1. Find", "2. Make folders", "3. Move"]),
        AutopilotStepLogEntry(id: 2, kind: .step, date: Date(), step: 1, intent: "Finding screenshots", tool: "files_search", tier: .directAPI,
                              arguments: "folder: ~/Desktop, kind: screenshot", result: "5 hits", durationMS: 182,
                              inputTokens: 1200, outputTokens: 80, costUSD: 0.0042, screenshots: ["screenshot-01.jpg"]),
        AutopilotStepLogEntry(id: 3, kind: .step, step: 2, intent: "Moving", tool: "files_move", tier: .accessibility,
                              arguments: "Move 5 items", result: "NOT_ALLOWED", isError: true,
                              screenshots: ["screenshot-02.jpg", "screenshot-03.jpg"]),
        AutopilotStepLogEntry(id: 4, kind: .confirmation, prompt: "Trash 2 files?", details: ["a.txt", "b.txt"], answer: "decline", tainted: true),
        AutopilotStepLogEntry(id: 5, kind: .classification, result: "press Send: outward"),
        AutopilotStepLogEntry(id: 6, kind: .error, result: "rate limited", isError: true),
    ]

    @Test func screenshotPathsCannotEscapeTheTaskFolder() {
        let location = TaskLogLocation(baseDirectory: URL(fileURLWithPath: "/tmp/qalm-test-base"))
        let id = TaskID(rawValue: "task-1")
        #expect(location.screenshotURL("shots/0001.jpg", for: id)?.path == "/tmp/qalm-test-base/Autopilot/tasks/task-1/shots/0001.jpg")
        #expect(location.screenshotURL("../task-2/log.jsonl", for: id) == nil)
        #expect(location.screenshotURL("/etc/passwd", for: id) == nil)
        #expect(location.screenshotURL("a/../../b", for: id) == nil)
        #expect(location.tasksDirectory.path == "/tmp/qalm-test-base/Autopilot/tasks")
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
        let text = TaskLogExporter.markdown(snapshot: task, entries: Self.sample)
        for needle in ["Move the screenshots", "Partly done", "$0.042", "Moved 4 of 5", "files_search", "(API)", "(AX)", "screenshot-01.jpg", "screenshot-03.jpg",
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

@MainActor @Suite(.timeLimit(.minutes(5))) struct TaskPanelModelTests {
    private func make(_ tasks: [AutopilotTaskSnapshot] = []) -> (TaskPanelModel, FakeAutopilot, URL) {
        let engine = FakeAutopilot()
        engine.tasks = tasks
        let base = makeTempDirectory()
        return (TaskPanelModel(control: engine, location: TaskLogLocation(baseDirectory: base)), engine, base)
    }

    /// Waits until `condition` holds, waking on each change of the model's published state (no
    /// polling and no wall-clock deadline, so a busy main actor cannot fail it). A state that is
    /// never reached ends when the suite's time limit cancels the test, recorded here.
    private func settle(_ model: TaskPanelModel, sourceLocation: SourceLocation = #_sourceLocation,
                        until condition: () -> Bool) async {
        while !condition() {
            if Task.isCancelled {
                Issue.record("TaskPanelModel did not reach the expected state (time limit)", sourceLocation: sourceLocation)
                return
            }
            await Self.nextChange(of: model)
        }
    }

    /// Returns at the next change to the model's tasks, selection or log entries, or when the
    /// waiting task is cancelled.
    private static func nextChange(of model: TaskPanelModel) async {
        let once = ResumeOnce()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                once.set(continuation)
                withObservationTracking {
                    _ = model.tasks
                    _ = model.selectedID
                    _ = model.entries
                } onChange: {
                    once.resume()
                }
                if Task.isCancelled { once.resume() }
            }
        } onCancel: {
            once.resume()
        }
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

    @Test func resumeOnAnInterruptedTaskReachesTheEngine() {
        var task = Snap.task(.done(.interrupted))
        task.canResume = true
        let (model, engine, _) = make([task])
        model.resumeInterrupted(task.id)
        #expect(engine.calls == [.resumeInterrupted(task.id)])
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

    @Test func theLogOfTheSelectedTaskComesFromTheEngineAndFollowsNewRounds() async throws {
        let task = Snap.task(.running, plan: Snap.simplePlan, step: 1)
        let (model, engine, _) = make([task])
        engine.stepLogs[task.id] = [AutopilotStepLogEntry(id: 0, kind: .step, step: 1, tool: "files_list", result: "ok")]
        model.select(task.id)
        await settle(model) { model.entries.count == 1 }
        #expect(model.entries.first?.tool == "files_list")
        engine.stepLogs[task.id]?.append(AutopilotStepLogEntry(id: 1, kind: .step, step: 2, tool: "files_move", result: "ok"))
        var next = task
        next.toolRounds = 2
        model.apply([next])
        await settle(model) { model.entries.count == 2 }
        #expect(model.entries.map(\.tool) == ["files_list", "files_move"])
    }

    @Test func exportBuildsMarkdownForAnyTaskInTheList() async throws {
        let task = Snap.task(.done(.succeeded), summary: "All moved")
        let (model, engine, _) = make([task])
        engine.stepLogs[task.id] = [AutopilotStepLogEntry(id: 0, kind: .step, step: 1, tool: "files_move", result: "moved 5")]
        let text = try #require(await model.exportText(for: task.id))
        #expect(text.contains("All moved") && text.contains("files_move"))
        #expect(await model.exportText(for: TaskID()) == nil)
    }
}

/// Resumes a continuation once, from whichever of the model change or the cancellation comes
/// first; a resume before the continuation is set is kept and applied when it is.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var resumed = false

    func set(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        let early = resumed
        if !early { self.continuation = continuation }
        lock.unlock()
        if early { continuation.resume() }
    }

    func resume() {
        lock.lock()
        let pending = continuation
        continuation = nil
        resumed = true
        lock.unlock()
        pending?.resume()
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
        #expect(model.logRetentionDays == 30 && model.logMaxMegabytes == 200 && model.places.isEmpty)
        #expect(model.prices == AutopilotPriceTable.defaults.rows)
        #expect(model.roots == ["~/Desktop", "~/Documents", "~/Downloads"])
    }

    @Test func everyChangeIsWrittenThroughToTheCoreKeysTheEngineReads() {
        let (model, store) = make()
        model.skipPlanCard = true
        model.neverSendScreenshots = true
        model.toolRounds = 40
        model.activeMinutes = 7
        model.costCeiling = 1.25
        model.dailyCeiling = 8
        model.contactsEnabled = true
        model.openMailDrafts = true
        model.logRetentionDays = 10
        model.logMaxMegabytes = 60
        #expect(store.get(.autopilotSkipPlanCard) && store.get(.autopilotNeverSendScreenshots))
        #expect(store.get(.autopilotToolRounds) == 40 && store.get(.autopilotActiveSeconds) == 420)
        #expect(store.get(.autopilotTaskUSD) == 1.25 && store.get(.autopilotDailyUSD) == 8)
        #expect(store.get(.autopilotContactsEnabled) && store.get(.autopilotOpenMailDrafts))
        #expect(store.get(.autopilotLogRetentionDays) == 10 && store.get(.autopilotLogMaxMegabytes) == 60)
        let reread = AutopilotSettingsModel(settings: store)
        #expect(reread.toolRounds == 40 && reread.activeMinutes == 7)
    }

    /// The engine's tests read the budgets under these exact names (EngineTests
    /// `budgetsComeFromTheSharedSettingNames`), so the pane and the engine cannot drift apart.
    @Test func theBudgetControlsWriteTheNamesTheEngineReads() {
        let (model, store) = make()
        model.toolRounds = 30
        model.activeMinutes = 2
        model.costCeiling = 0.75
        model.dailyCeiling = 3
        #expect(store.get(SettingKey<Int>("autopilot.budget.toolRounds", default: 0)) == 30)
        #expect(store.get(SettingKey<Double>("autopilot.budget.activeSeconds", default: 0)) == 120)
        #expect(store.get(SettingKey<Double>("autopilot.budget.taskUSD", default: 0)) == 0.75)
        #expect(store.get(SettingKey<Double>("autopilot.budget.dailyUSD", default: 0)) == 3)
    }

    @Test func aPlaceEncodesInTheShapeTheToolsTargetReads() throws {
        let data = try JSONEncoder().encode(AutopilotPlace(name: "my professor", kind: .contact, target: "ada@uni.edu"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(object == ["name": "my professor", "kind": "contact", "target": "ada@uni.edu"])
        #expect(Set(AutopilotPlace.Kind.allCases.map(\.rawValue)) == ["folder", "file", "url", "playlist", "app", "contact"])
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
        #expect(model.roots == AutopilotRoots.defaults)
    }

    @Test func appAccessDefaultsOverridesAndTheDenyWarning() {
        let (model, store) = make()
        #expect(AutopilotAppAccessDefaults.level(for: "com.apple.mail") == .act && AutopilotAppAccessDefaults.level(for: "com.apple.Terminal") == .launch)
        #expect(AutopilotAppAccessDefaults.level(for: "com.jetbrains.goland") == .launch && AutopilotAppAccessDefaults.level(for: "com.apple.Passwords") == .deny)
        #expect(AutopilotAppAccessDefaults.level(for: "com.bank.app", category: "public.app-category.finance") == .deny)
        #expect(AutopilotAppAccessDefaults.level(for: "com.example.unknown") == nil)
        #expect(model.needsWarning("com.apple.Passwords", to: .read) && !model.needsWarning("com.apple.Passwords", to: .deny))
        #expect(!model.needsWarning("com.apple.mail", to: .deny))
        model.setAccess("com.apple.mail", to: .read)
        #expect(store.get(.autopilotAppAccess) == ["com.apple.mail": .read])
        #expect(model.accessRows.first { $0.bundleID == "com.apple.mail" }?.level == .read && model.accessRows.first { $0.bundleID == "com.apple.mail" }?.isOverride == true)
        model.setAccess("com.apple.mail", to: .act)             // back to the default: no override stored
        #expect(model.access.isEmpty)
        model.setAccess("com.example.new", to: .deny)
        model.resetAccess("com.example.new")
        #expect(model.access.isEmpty)
        #expect(AutopilotAppAccessLevel.deny < .launch && .launch < .read && .read < .act)
    }

    /// The engine honours a lifted default deny only when the app is also in
    /// `autopilot.deniedAppOverrides`; the pane writes both, and clears both on reset.
    @Test func liftingADefaultDenyWritesTheOverrideTheEngineNeeds() {
        let (model, store) = make()
        #expect(model.accessRows.first { $0.bundleID == "com.apple.Passwords" }?.level == .deny)
        model.setAccess("com.apple.Passwords", to: .read)
        #expect(store.get(.autopilotAppAccess) == ["com.apple.Passwords": .read])
        #expect(store.get(.autopilotDeniedAppOverrides) == ["com.apple.Passwords"])
        #expect(model.accessRows.first { $0.bundleID == "com.apple.Passwords" }?.level == .read)
        model.setAccess("com.apple.Passwords", to: .deny)
        #expect(store.get(.autopilotAppAccess).isEmpty && store.get(.autopilotDeniedAppOverrides).isEmpty)
        model.setAccess("dev.qalm.qalm", to: .act)              // qalm itself is never a target
        #expect(model.access.isEmpty && !model.accessRows.contains { $0.bundleID == "dev.qalm.qalm" })
    }

    @Test func placesAreKeyedByNameIgnoringCase() {
        let (model, store) = make()
        model.savePlace(AutopilotPlace(name: " Project X ", kind: .folder, target: "/a"))
        model.savePlace(AutopilotPlace(name: "project x", kind: .folder, target: "/b"))
        model.savePlace(AutopilotPlace(name: "", kind: .file, target: "/c"))
        model.savePlace(AutopilotPlace(name: "empty", kind: .file, target: "  "))
        #expect(store.get(.autopilotPlaces) == [AutopilotPlace(name: "project x", kind: .folder, target: "/b")])
        model.removePlace(model.places[0])
        #expect(model.places.isEmpty)
    }

    @Test func pricesRejectZeroAndKeepUneditedRatesOfABuiltInRow() {
        let (model, _) = make()
        model.savePrice(AutopilotModelPrice(model: "zero", inputPerMTok: 0, outputPerMTok: 5))
        model.savePrice(AutopilotModelPrice(model: "zero", inputPerMTok: 5, outputPerMTok: 0))
        #expect(model.prices == AutopilotPriceTable.defaults.rows)
        model.savePrice(AutopilotModelPrice(model: "claude-haiku-5-5", inputPerMTok: 0.2, outputPerMTok: 0.6))
        let haiku = model.prices.first { $0.model == "claude-haiku-5-5" }
        #expect(haiku?.inputPerMTok == 0.2 && haiku?.outputPerMTok == 0.6)
        #expect(haiku?.cacheReadPerMTok == 0.01 && haiku?.cacheWritePerMTok == 0.125)
        #expect(haiku?.longContextThreshold == 100_000 && haiku?.longInputPerMTok == 0.50 && haiku?.longOutputPerMTok == 2.50)
    }

    @Test func pricesRejectNegativesReplaceByModelAndReachTheEngineTable() {
        let (model, store) = make()
        model.savePrice(AutopilotModelPrice(model: "m1", inputPerMTok: 5, outputPerMTok: 25))
        model.savePrice(AutopilotModelPrice(model: "m1", inputPerMTok: 6, outputPerMTok: 26))
        model.savePrice(AutopilotModelPrice(model: "bad", inputPerMTok: -1, outputPerMTok: 1))
        model.savePrice(AutopilotModelPrice(model: " ", inputPerMTok: 1, outputPerMTok: 1))
        #expect(model.prices == AutopilotPriceTable.defaults.rows + [AutopilotModelPrice(model: "m1", inputPerMTok: 6, outputPerMTok: 26)])
        let table = store.get(.autopilotPriceTable)
        #expect(table.cost(of: Usage(inputTokens: 1_000_000), model: "m1") == 6)
        model.removePrice(model.prices[0])                       // Opus removed: still charged, never free
        #expect(store.get(.autopilotPriceTable).cost(of: Usage(inputTokens: 1_000_000), model: "claude-opus-5-5") == 4)
        model.resetPrices()
        #expect(store.get(.autopilotPriceTable) == .defaults)
    }

    @Test func theDisclosureSaysWhatLeavesTheMac() {
        #expect(AutopilotDisclosure.text.contains("Anthropic API") && AutopilotDisclosure.text.contains("screenshots"))
        #expect(AutopilotDisclosure.text.contains("never sends email"))
    }
}
