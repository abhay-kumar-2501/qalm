import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmLauncher

/// Script folders are temp directories; processes are faked (no script runs here).
@MainActor final class ScriptRig {
    let dir: URL
    let settings = FakeSettings()
    let runner = FakeScriptRunner()
    let confirm = MockConfirm()
    let activities = FakeActivities()
    let presenter = FakeOutputPresenter()
    let pasteboardGuard = PasteboardGuard()
    let pasteboardName = privatePasteboardName()
    let catalog: ScriptCatalog
    let controller: ScriptsController

    init(using custom: (any ScriptProcessRunning)? = nil, inlineRevealDelay: Duration = .milliseconds(600),
         islandIsListening: Bool = true) throws {
        dir = try makeTempDirectory()
        let dir = dir
        catalog = ScriptCatalog(folders: { [dir] })
        controller = ScriptsController(catalog: catalog, runner: custom ?? runner, settings: settings, confirm: confirm,
                                       activities: activities, presenter: presenter, pasteboardGuard: pasteboardGuard,
                                       pasteboardName: pasteboardName, environment: ["PATH": "/usr/bin:/bin"],
                                       inlineRevealDelay: inlineRevealDelay, islandIsListening: { islandIsListening })
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: dir)
        NSPasteboard(name: pasteboardName).releaseGlobally()
    }

    /// Marks the current content as already run, so only other rules can make it dangerous.
    func trust(_ url: URL) throws {
        let hash = ScriptRisk.sha256(try Data(contentsOf: url))
        var hashes = settings.get(.launcherScriptHashes)
        hashes[url.path] = hash
        settings.set(.launcherScriptHashes, hashes)
    }

    func entry(_ title: String) throws -> ScriptEntry {
        catalog.refreshIfNeeded()
        return try #require(catalog.entries.first { $0.title == title })
    }
}

@MainActor struct ScriptCatalogTests {
    @Test func scansRunnableAndRefusedFiles() throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        try writeScript("#!/bin/sh\n# @qalm.title Say Hello\necho hi\n", named: "hello.sh", in: rig.dir)
        try writeScript("#!/bin/sh\necho x\n", named: "plain.sh", in: rig.dir, permissions: 0o644)
        try writeScript("#!/bin/sh\necho x\n", named: "shared.sh", in: rig.dir, permissions: 0o777)
        try writeScript("#!/bin/sh\necho x\n", named: ".hidden.sh", in: rig.dir)
        try FileManager.default.createDirectory(at: rig.dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: rig.dir.appendingPathComponent("link.sh"),
                                                   withDestinationURL: rig.dir.appendingPathComponent("hello.sh"))
        rig.catalog.refreshIfNeeded()
        #expect(rig.catalog.runnable.map(\.title) == ["Say Hello"])
        let refused = Dictionary(uniqueKeysWithValues: rig.catalog.refused.map { ($0.url.lastPathComponent, $0.refusal) })
        #expect(refused == ["plain.sh": .notExecutable, "shared.sh": .writableByOthers, "link.sh": .notRegularFile])
        let hello = try rig.entry("Say Hello")
        #expect(hello.contentHash.count == 64)
        #expect(hello.head.hasPrefix("#!/bin/sh"))
        #expect(hello.activityID == "launcher.script.hello.sh")
    }

    @Test func rescansOnlyWhenTheFolderChanges() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        try writeScript("#!/bin/sh\necho a\n", named: "a.sh", in: rig.dir)
        rig.catalog.refreshIfNeeded()
        #expect(rig.catalog.scanCount == 1)
        rig.catalog.refreshIfNeeded()
        rig.catalog.refreshIfNeeded()
        #expect(rig.catalog.scanCount == 1)   // nothing changed: no rescan
        try await Task.sleep(for: .milliseconds(20))
        try writeScript("#!/bin/sh\necho b\n", named: "b.sh", in: rig.dir)
        // Make sure the folder's date moves even on coarse file systems.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: rig.dir.path)
        rig.catalog.refreshIfNeeded()
        #expect(rig.catalog.scanCount == 2)
        #expect(rig.catalog.entries.map(\.title) == ["a", "b"])
    }

    @Test func aMissingFolderIsEmptyNotAnError() {
        let catalog = ScriptCatalog(folders: { [URL(fileURLWithPath: "/nonexistent/qalm-\(UUID().uuidString)")] })
        catalog.refreshIfNeeded()
        #expect(catalog.entries.isEmpty)
    }

    @Test func foldersSettingAddsToTheDefaultFolder() {
        let settings = FakeSettings()
        settings.set(.launcherScriptFolders, ["~/bin/scripts", "/opt/s", "/opt/s/"])
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-\(UUID().uuidString)", isDirectory: true)
        let folders = ScriptCatalog.folders(settings: settings, settingsDirectory: base).map(\.path)
        #expect(folders.first == ScriptCatalog.defaultFolder(in: base).path)
        #expect(folders.first?.hasSuffix("Scripts") == true)
        #expect(folders.contains((("~/bin/scripts") as NSString).expandingTildeInPath))
        #expect(folders.filter { $0 == "/opt/s" }.count == 1)
    }

    @Test func findOnlyKnowsScriptsInTheFolders() throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\n# @qalm.title Build\n", named: "build.sh", in: rig.dir)
        #expect(rig.catalog.find("build")?.url == url)
        #expect(rig.catalog.find("build.sh")?.url == url)
        #expect(rig.catalog.find(url.path)?.url == url)
        #expect(rig.catalog.find("/bin/ls") == nil)
        #expect(rig.catalog.find("") == nil)
    }
}

@MainActor struct ScriptRunFlowTests {
    @Test func aNewScriptAsksFirstAndADeclineRunsNothing() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\necho hi\n", named: "hi.sh", in: rig.dir)
        rig.confirm.answer = false
        let result = await rig.controller.runFromUser(try rig.entry("hi"), arguments: [])
        #expect(result == nil)
        #expect(rig.runner.requests.isEmpty)
        let request = try #require(rig.confirm.requests.first)
        #expect(request.style == .destructive)
        #expect(request.message.contains("not run before"))
        #expect(request.detail?.contains("hi.sh") == true)
        #expect(request.detail?.contains("echo hi") == true)
        #expect(rig.settings.get(.launcherScriptHashes)[url.path] == nil)
    }

    @Test func aConfirmedRunStoresTheHashSoTheNextRunDoesNotAsk() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\necho hi\n", named: "hi.sh", in: rig.dir)
        rig.confirm.answer = true
        _ = await rig.controller.runFromUser(try rig.entry("hi"), arguments: ["x"])
        #expect(rig.confirm.requests.count == 1)
        #expect(rig.settings.get(.launcherScriptHashes)[url.path] == ScriptRisk.sha256(try Data(contentsOf: url)))
        _ = await rig.controller.runFromUser(try rig.entry("hi"), arguments: [])
        #expect(rig.confirm.requests.count == 1)   // unchanged and harmless: no second question
        #expect(rig.runner.requests.count == 2)
        let request = try #require(rig.runner.requests.first)
        #expect(request.executable == url)
        #expect(request.arguments == ["x"])
        #expect(request.workingDirectory.path == rig.dir.path)
        #expect(request.timeout == 60)
        #expect(request.outputLimit == 1_048_576)
        #expect(request.killGrace == 2)
        #expect(request.environment["PATH"] == "/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin")
    }

    @Test func aChangedScriptAsksAgainEvenWithoutARescan() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\necho hi\n", named: "hi.sh", in: rig.dir)
        try rig.trust(url)
        let scanned = try rig.entry("hi")
        // Edited in place after the scan: the folder date may not move, the run re-reads the file.
        try Data("#!/bin/sh\necho changed\n".utf8).write(to: url)
        rig.confirm.answer = false
        _ = await rig.controller.runFromUser(scanned, arguments: [])
        #expect(rig.confirm.requests.first?.message.contains("changed since it last ran") == true)
        #expect(rig.runner.requests.isEmpty)
    }

    @Test func confirmTagAndRiskyPatternsAlwaysAsk() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let tagged = try writeScript("#!/bin/sh\n# @qalm.confirm true\necho hi\n", named: "tagged.sh", in: rig.dir)
        let risky = try writeScript("#!/bin/sh\nrm -rf \"$1\"\n", named: "risky.sh", in: rig.dir)
        try rig.trust(tagged)
        try rig.trust(risky)
        rig.confirm.answer = true
        _ = await rig.controller.runFromUser(try rig.entry("tagged"), arguments: [])
        _ = await rig.controller.runFromUser(try rig.entry("tagged"), arguments: [])
        _ = await rig.controller.runFromUser(try rig.entry("risky"), arguments: [])
        #expect(rig.confirm.requests.count == 3)
        #expect(rig.confirm.requests[0].message.contains("asks for confirmation"))
        #expect(rig.confirm.requests[2].message.contains("rm -r"))
        #expect(rig.runner.requests.count == 3)
    }

    @Test func aRefusedScriptNeverRuns() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\necho hi\n", named: "hi.sh", in: rig.dir)
        try rig.trust(url)
        let scanned = try rig.entry("hi")
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: url.path)
        rig.confirm.answer = true
        #expect(await rig.controller.runFromUser(scanned, arguments: []) == nil)
        #expect(rig.runner.requests.isEmpty)
        #expect(rig.confirm.requests.isEmpty)
    }

    @Test func outputModeShowsThePanelWithCopyRerunAndStop() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\n# @qalm.timeout 5\necho hi\n", named: "out.sh", in: rig.dir)
        try rig.trust(url)
        let result = await rig.controller.runFromUser(try rig.entry("out"), arguments: ["a"])
        #expect(result?.output == "hello\nworld\n")
        let model = try #require(rig.presenter.shown.first)
        #expect(model.output == "hello\nworld\n")
        #expect(!model.isRunning)
        #expect(model.statusCaption.hasPrefix("exit 0 · "))
        #expect(rig.runner.requests.first?.timeout == 5)

        // Copy writes the (private) pasteboard only when asked, marked as our own write.
        let pasteboard = NSPasteboard(name: rig.pasteboardName)
        #expect(pasteboard.string(forType: .string) == nil)
        model.onCopy()
        #expect(pasteboard.string(forType: .string) == "hello\nworld\n")
        #expect(rig.pasteboardGuard.isOwnWrite(changeCount: pasteboard.changeCount))

        _ = await rig.controller.rerun(model)
        #expect(rig.runner.requests.count == 2)
        #expect(rig.runner.requests[1].arguments == ["a"])
        #expect(rig.presenter.shown.count == 1)   // same panel
    }

    @Test func truncatedOutputSaysSo() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\necho hi\n", named: "big.sh", in: rig.dir)
        try rig.trust(url)
        rig.runner.result.truncated = true
        _ = await rig.controller.runFromUser(try rig.entry("big"), arguments: [])
        #expect(rig.presenter.shown.first?.statusCaption.contains("truncated at 1 MB") == true)
    }

    @Test func inlineModeKeepsTheFirstLineForTheRow() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\n# @qalm.mode inline\necho hi\n", named: "in.sh", in: rig.dir)
        try rig.trust(url)
        _ = await rig.controller.runFromUser(try rig.entry("in"), arguments: [])
        #expect(rig.controller.inlineResults[url.path] == "hello")
        #expect(rig.presenter.shown.isEmpty)
        let provider = ScriptsProvider(controller: rig.controller)
        let row = try #require(await collect(provider, "in").first?.first)
        #expect(row.subtitle == "→ hello")
    }

    @Test func silentModePostsOnlyAnActivity() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\n# @qalm.mode silent\n# @qalm.title Ping\necho hi\n", named: "ping.sh", in: rig.dir)
        try rig.trust(url)
        _ = await rig.controller.runFromUser(try rig.entry("Ping"), arguments: [])
        #expect(rig.presenter.shown.isEmpty)
        let activity = try #require(rig.activities.posted.first)
        #expect(activity.id == "launcher.script.ping.sh")
        #expect(activity.kind == .notice)
        #expect(activity.lifetime == .transient(seconds: 4))
        #expect(activity.title == "Ping")
        #expect(activity.subtitle == "hello")
        #expect(activity.readout == .text("exit 0"))
    }

    @Test func aSlowInlineScriptShowsRunningOnTheIslandWithStop() async throws {
        let rig = try ScriptRig(using: BlockingScriptRunner(), inlineRevealDelay: .milliseconds(20))
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\n# @qalm.mode inline\nsleep 30\n", named: "slow.sh", in: rig.dir)
        try rig.trust(url)
        let entry = try rig.entry("slow")
        let run = Task { @MainActor in await rig.controller.runFromUser(entry, arguments: []) }
        let runningID = ScriptsController.runningActivityID(entry)
        for _ in 0..<2000 where !rig.activities.posted.contains(where: { $0.id == runningID }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        let running = try #require(rig.activities.posted.first { $0.id == runningID })
        #expect(running.lifetime == .ongoing)
        #expect(running.actions.map(\.title) == ["Stop", "Show output"])
        #expect(rig.presenter.shown.isEmpty)                  // no panel takes focus
        // The command bar row of the running script stops it too.
        let row = try #require(await collect(ScriptsProvider(controller: rig.controller), "slow").first?.first)
        #expect(row.subtitle == "Running… · Return stops it")
        running.actions[0].run()                              // Stop on the Island
        let result = try #require(await run.value)
        #expect(result.stopped)
        #expect(rig.activities.ended.contains(runningID))
        #expect(rig.controller.inlineResults[url.path] == "stopped")
    }

    @Test func withTheIslandOffTheSlowScriptPanelDoesNotTakeFocus() async throws {
        let rig = try ScriptRig(using: BlockingScriptRunner(), inlineRevealDelay: .milliseconds(20), islandIsListening: false)
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\n# @qalm.mode inline\nsleep 30\n", named: "slow.sh", in: rig.dir)
        try rig.trust(url)
        let entry = try rig.entry("slow")
        let run = Task { @MainActor in await rig.controller.runFromUser(entry, arguments: []) }
        for _ in 0..<2000 where rig.presenter.shownInBackground.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let model = try #require(rig.presenter.shownInBackground.first)
        #expect(rig.presenter.shown.isEmpty)
        #expect(model.statusCaption == "Running…")
        let row = try #require(await collect(ScriptsProvider(controller: rig.controller), "slow").first?.first)
        _ = await row.action(command("slow"))                  // Return on the row stops it
        #expect(model.isStopping)
        let result = try #require(await run.value)
        #expect(result.stopped)
    }

    @Test func aQuickInlineScriptNeverShowsThePanel() async throws {
        let rig = try ScriptRig(inlineRevealDelay: .seconds(5))
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\n# @qalm.mode inline\necho hi\n", named: "quick.sh", in: rig.dir)
        try rig.trust(url)
        _ = await rig.controller.runFromUser(try rig.entry("quick"), arguments: [])
        #expect(rig.presenter.shown.isEmpty)
    }

    @Test func closingThePanelKeepsTheScriptRunningAndReportsTheEnd() async throws {
        let runner = BlockingScriptRunner()
        let rig = try ScriptRig(using: runner)
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\n# @qalm.title Long\nsleep 30\n", named: "long.sh", in: rig.dir)
        try rig.trust(url)
        let entry = try rig.entry("Long")
        let run = Task { @MainActor in await rig.controller.runFromUser(entry, arguments: []) }
        await rig.presenter.waitForShown(1)
        let model = try #require(rig.presenter.shown.first)
        model.panelClosed = true                       // what closing the panel does
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.isRunning)                       // closing did not kill it
        #expect(runner.cancelled == 0)
        // The Island can still stop it.
        let running = try #require(rig.activities.posted.first { $0.id == ScriptsController.runningActivityID(entry) })
        #expect(running.actions.first?.title == "Stop")
        runner.finish(output: "done\n")
        let result = try #require(await run.value)
        #expect(result.succeeded)
        #expect(rig.activities.posted.last?.title == "Long")   // the end is still reported
    }

    @Test func stopAllEndsRunningOutputScripts() async throws {
        let runner = BlockingScriptRunner()
        let rig = try ScriptRig(using: runner)
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\nsleep 30\n", named: "hang.sh", in: rig.dir)
        try rig.trust(url)
        let entry = try rig.entry("hang")
        let run = Task { @MainActor in await rig.controller.runFromUser(entry, arguments: []) }
        await rig.presenter.waitForShown(1)
        rig.controller.stopAll()
        let result = try #require(await run.value)
        #expect(result.stopped)
        #expect(runner.cancelled == 1)
    }

    @Test func stopAllClosesPanels() throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        rig.controller.stopAll()
        #expect(rig.presenter.closed == 1)
    }
}

@MainActor @Suite(.timeLimit(.minutes(2))) struct ScriptsProviderTests {
    @Test func titleThenArguments() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let url = try writeScript("#!/bin/sh\n# @qalm.title Search Notes\n# @qalm.argument1 term\necho\n", named: "s.sh", in: rig.dir)
        try rig.trust(url)
        let provider = ScriptsProvider(controller: rig.controller)
        let bare = try #require(await collect(provider, "search notes").first?.first)
        #expect(bare.subtitle == "Script · type <term>")
        #expect(bare.score == 0.97)
        let host = MockHost()
        let row = try #require(await collect(provider, "Search Notes 'swift testing' now").first?.first)
        #expect(row.title == "Search Notes")
        let outcome = await row.action(command("Search Notes 'swift testing' now", host: host))
        #expect(isDismiss(outcome))
        #expect(host.hideCount == 1)
        await rig.runner.waitForRequests(1)   // the run starts on a task of its own
        #expect(rig.runner.requests.first?.arguments == ["swift testing", "now"])
        let fuzzy = try #require(await collect(provider, "srch").first?.first)
        #expect(fuzzy.score < 0.97)
    }

    @Test func refusedScriptsShowTheReasonAndDoNothing() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        try writeScript("#!/bin/sh\necho\n", named: "notexec.sh", in: rig.dir, permissions: 0o600)
        let provider = ScriptsProvider(controller: rig.controller)
        let row = try #require(await collect(provider, "notexec").first?.first)
        #expect(row.subtitle?.contains("Refused: not executable") == true)
        let host = MockHost()
        let outcome = await row.action(command("notexec", host: host))
        if case .keepOpen = outcome {} else { Issue.record("expected keepOpen") }
        #expect(rig.runner.requests.isEmpty)
        #expect(host.hideCount == 0)
    }

    @Test func dangerousRowsSayTheyAskFirst() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        try writeScript("#!/bin/sh\necho new\n", named: "fresh.sh", in: rig.dir)
        let row = try #require(await collect(ScriptsProvider(controller: rig.controller), "fresh").first?.first)
        #expect(row.subtitle?.hasSuffix("asks first") == true)
    }

    @Test func staysOutOfReservedQueries() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        try writeScript("#!/bin/sh\necho\n", named: "fire.sh", in: rig.dir)
        let provider = ScriptsProvider(controller: rig.controller)
        for text in ["", ":fire", "=fire", "? fire"] {
            #expect(await collect(provider, text).isEmpty, "\(text)")
        }
    }

    @Test func matchRule() {
        #expect(ScriptsProvider.match("deploy", title: "Deploy")?.arguments == "")
        #expect(ScriptsProvider.match("Deploy  main now", title: "Deploy")?.arguments == "main now")
        #expect(ScriptsProvider.match("Depl", title: "Deploy")?.score ?? 1 < 0.97)
        #expect(ScriptsProvider.match("Deployment", title: "Deploy") == nil)   // not the title plus a space
        #expect(ScriptsProvider.match("zzz", title: "Deploy") == nil)
    }
}

@MainActor struct ScriptVerbTests {
    @Test func effectFollowsTheScriptsFlag() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        let safe = try writeScript("#!/bin/sh\necho ok\n", named: "safe.sh", in: rig.dir)
        try writeScript("#!/bin/sh\necho new\n", named: "new.sh", in: rig.dir)
        let risky = try writeScript("#!/bin/sh\nsudo ls\n", named: "risky.sh", in: rig.dir)
        try writeScript("#!/bin/sh\necho\n", named: "refused.sh", in: rig.dir, permissions: 0o666)
        try rig.trust(safe)
        try rig.trust(risky)
        #expect(rig.controller.verbEffect(named: "safe") == .outward)
        #expect(rig.controller.verbEffect(named: "new") == .destructive)
        #expect(rig.controller.verbEffect(named: "risky") == .destructive)
        #expect(rig.controller.verbEffect(named: "refused") == .destructive)
        #expect(rig.controller.verbEffect(named: "missing") == .destructive)
        #expect(rig.controller.verbEffect(named: nil) == .destructive)
    }

    @Test func aVerbRunNeverConfirmsAndRefusesRefusedScripts() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        try writeScript("#!/bin/sh\nsudo ls\n", named: "risky.sh", in: rig.dir)
        try writeScript("#!/bin/sh\necho\n", named: "refused.sh", in: rig.dir, permissions: 0o666)
        let ok = await rig.controller.runAsVerb(named: "risky", arguments: "a 'b c'")
        #expect(ok == .done("hello"))
        #expect(rig.confirm.requests.isEmpty)
        #expect(rig.runner.requests.first?.arguments == ["a", "b c"])
        let refused = await rig.controller.runAsVerb(named: "refused", arguments: nil)
        if case .failed(let message) = refused { #expect(message.contains("refused")) } else { Issue.record("expected failure") }
        let missing = await rig.controller.runAsVerb(named: "/bin/ls", arguments: nil)
        if case .failed = missing {} else { Issue.record("expected failure") }
        #expect(rig.runner.requests.count == 1)
    }

    @Test func aFailingScriptFailsTheVerb() async throws {
        let rig = try ScriptRig()
        defer { rig.cleanUp() }
        try writeScript("#!/bin/sh\nexit 2\n", named: "bad.sh", in: rig.dir)
        rig.runner.result.exitCode = 2
        #expect(await rig.controller.runAsVerb(named: "bad", arguments: nil) == .failed("bad: exit 2"))
    }
}

extension FakeOutputPresenter {
    /// Returns once `count` panels were shown (or the test's time limit cancels the wait).
    func waitForShown(_ count: Int) async {
        for _ in 0..<2000 where shown.count < count && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

/// A runner that never finishes on its own: it ends when its task is cancelled (as the real one
/// does: that is Stop) or when the test calls `finish`.
final class BlockingScriptRunner: ScriptProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<ScriptRunResult, Never>?
    private var cancelledCount = 0
    var cancelled: Int { lock.withLock { cancelledCount } }

    private func result(stopped: Bool, output: String) -> ScriptRunResult {
        ScriptRunResult(output: output, truncated: false, exitCode: stopped ? 15 : 0, signal: stopped ? 15 : nil,
                        duration: 0.01, timedOut: false, stopped: stopped, launchError: nil)
    }

    func run(_ request: ScriptRunRequest) async -> ScriptRunResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<ScriptRunResult, Never>) in
                let already = lock.withLock { () -> Bool in
                    if Task.isCancelled { return true }
                    waiter = c
                    return false
                }
                if already { c.resume(returning: result(stopped: true, output: "")) }
            }
        } onCancel: {
            let pending = lock.withLock { () -> CheckedContinuation<ScriptRunResult, Never>? in
                cancelledCount += 1
                defer { waiter = nil }
                return waiter
            }
            pending?.resume(returning: result(stopped: true, output: ""))
        }
    }

    func finish(output: String) {
        let pending = lock.withLock { () -> CheckedContinuation<ScriptRunResult, Never>? in
            defer { waiter = nil }
            return waiter
        }
        pending?.resume(returning: result(stopped: false, output: output))
    }
}
