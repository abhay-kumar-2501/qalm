import AppKit
import Foundation
import Testing
@testable import QalmCore

/// Records how often an action ran (actions are `@MainActor` closures).
@MainActor final class RunLog {
    var runs: [String] = []
    func action(_ name: String) -> CommandAction {
        { [weak self] _ in
            self?.runs.append(name)
            return .keepOpen
        }
    }
}

@MainActor @Suite(.serialized) struct CommandBarControllerTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func makeBar(_ providers: [FixedProvider], usage: MemoryUsageStore? = nil) -> CommandBarController {
        let bar = CommandBarController()
        bar.now = { [now] in now }
        bar.usage = usage
        providers.forEach(bar.register)
        return bar
    }

    @Test func pipelineBoostsMergesAndSections() {
        let records = [CommandUsageRecord(id: "launcher.apps:b", title: "b", count: 15, lastUsed: now)]
        let sections = CommandBarController.sections(
            snapshots: [[cmd("launcher.apps:a", 0.55), cmd("launcher.apps:b", 0.5)], [cmd("claude.ask:q", 0, fallback: true)]],
            records: records, suggestions: [], now: now)
        #expect(sections.map(\.id) == ["apps", "fallback"])
        #expect(sections[0].items.map(\.id) == ["launcher.apps:b", "launcher.apps:a"])   // frecency before the merge
    }

    @Test func pipelinePutsSuggestionsFirstAndDropsDuplicates() {
        let suggestion = cmd("launcher.apps:a", 0)
        let sections = CommandBarController.sections(snapshots: [[cmd("launcher.apps:a", 0.5), cmd("launcher.apps:b", 0.4)]],
                                                     records: [], suggestions: [suggestion], now: now)
        #expect(sections.map(\.id) == ["suggestions", "apps"])
        #expect(sections[1].items.map(\.id) == ["launcher.apps:b"])
    }

    @Test func pipelineMergesUpTo48() {
        let providers = ["launcher.apps", "launcher.files", "control.system", "launcher.quicklinks", "capture:snippet", "launcher.emoji"]
        let many = (0..<80).map { cmd("\(providers[$0 % 6]):\($0)", Double($0) / 100) }
        let sections = CommandBarController.sections(snapshots: [many], records: [], suggestions: [], now: now)
        #expect(CommandSectioning.flatten(sections).count <= 48)
        #expect(CommandSectioning.flatten(sections).count > 9)
    }

    @Test func providerUpdatesInOneTurnCoalesceIntoOneRebuild() async {
        let providers = (0..<12).map { FixedProvider(id: "launcher.p\($0)", items: [cmd("launcher.p\($0):x", 0.5)]) }
        let bar = makeBar(providers)
        let before = bar.rebuildCount
        bar.queryChanged("x")                       // one synchronous rebuild for the query itself
        #expect(bar.rebuildCount == before + 1)
        await drainMainActor()
        #expect(bar.rebuildCount == before + 2)     // all 12 provider yields share one rebuild
    }

    @Test func queryFeedsProvidersIntoSections() async {
        let apps = FixedProvider(id: "launcher.apps", items: [cmd("launcher.apps:safari", 0.95), cmd("launcher.apps:mail", 0.5)])
        let windows = FixedProvider(id: "windows.commands", items: [cmd("windows.commands:left", 0.6)])
        let bar = makeBar([apps, windows])
        bar.queryChanged("sa")
        await drainMainActor()
        #expect(bar.model.sections.map(\.id) == ["top", "apps", "commands"])
        #expect(bar.model.rows.count == 3)
        #expect(bar.model.actionBarStatus?.text == "3 results")
        #expect(apps.queries == ["sa"])
    }

    @Test func aLongQueryIsWholeForAskAndCappedForTheHeavyProviders() async {
        let ask = FixedProvider(id: "claude.ask", items: [cmd("claude.ask:q", 0, fallback: true)])
        let files = FixedProvider(id: "launcher.files", items: [cmd("launcher.files:a", 0.5)])
        let bar = makeBar([ask, files])
        let pasted = String(repeating: "abcdefghij", count: 100)   // 1,000 characters
        bar.queryChanged(pasted)
        await drainMainActor()
        #expect(ask.queries.last == pasted)
        #expect(files.queries.last?.count == CommandBarController.providerQueryLimit)
        #expect(bar.model.query == pasted)
    }

    @Test func aLongQueryReachesTheChosenActionWhole() async {
        let seen = Box<String?>(nil)
        let action: CommandAction = { context in
            seen.value = context.query.text
            return .keepOpen
        }
        let ask = CommandItem(id: "claude.ask:q", title: "Ask Claude", score: 0.5, action: action)
        let bar = makeBar([FixedProvider(id: "claude.ask", items: [ask])])
        let pasted = String(repeating: "x", count: 1_000)
        bar.queryChanged(pasted)
        await drainMainActor()
        bar.handle(.runPrimary)
        await drainMainActor()
        #expect(seen.value == pasted)
    }

    @Test func runningAppsAreReadOncePerShowNotOncePerRebuild() async {
        let reads = Box(0)
        let apps = FixedProvider(id: "launcher.apps", items: [cmd("launcher.apps:a", 0.5)])
        let bar = makeBar([apps])
        let center = NotificationCenter()
        bar.workspaceCenter = center
        bar.runningAppPaths = { reads.value += 1; return ["/Applications/A.app"] }
        bar.queryChanged("a")
        await drainMainActor()
        bar.queryChanged("ab")
        await drainMainActor()
        bar.queryChanged("abc")
        await drainMainActor()
        #expect(reads.value == 1)
        #expect(bar.model.runningAppPaths == ["/Applications/A.app"])
        // An app launching or quitting makes the next rebuild read again.
        center.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        await eventually { !bar.runningAppsFresh }
        bar.queryChanged("abcd")
        await drainMainActor()
        #expect(reads.value == 2)
        bar.stopWatchingRunningApps()
    }

    @Test func emptyQueryShowsSuggestionsAndRunsThemByRequery() async {
        let usage = MemoryUsageStore()
        usage.records = [CommandUsageRecord(id: "launcher.apps:safari", title: "Safari", count: 3, lastUsed: now),
                         CommandUsageRecord(id: "launcher.apps:gone", title: "Gone", count: 1, lastUsed: now)]
        let log = RunLog()
        let apps = FixedProvider(id: "launcher.apps")
        apps.table["Safari"] = [CommandItem(id: "launcher.apps:safari", title: "Safari", score: 1, action: log.action("safari"))]
        apps.table["Gone"] = []
        let bar = makeBar([apps], usage: usage)
        bar.queryChanged("")
        await drainMainActor()
        #expect(bar.model.sections.first?.kind == .suggestions)
        #expect(bar.model.rows.map(\.id) == ["launcher.apps:safari", "launcher.apps:gone"])

        bar.run(row: 0, secondary: nil)
        await drainMainActor(30)
        #expect(log.runs == ["safari"])
        #expect(apps.queries.contains("Safari"))
        #expect(usage.records.first { $0.id == "launcher.apps:safari" }?.count == 4)   // recorded once

        bar.run(row: 1, secondary: nil)
        await drainMainActor(30)
        #expect(usage.removed == ["launcher.apps:gone"])
        #expect(bar.model.toast?.style == .failure)
    }

    @Test func rowsFromThePreviousQueryNeverRunAndAreDropped() async {
        let log = RunLog()
        let files = FixedProvider(id: "launcher.files")
        files.table["rep"] = [CommandItem(id: "launcher.files:report", title: "report.txt", score: 0.9, action: log.action("report"))]
        files.pending = ["repl"]                    // still searching for the new query
        let bar = makeBar([files])
        bar.staleGraceDuration = .seconds(600)      // the test drops stale rows itself
        bar.queryChanged("rep")
        await eventually { bar.model.rows.map(\.id) == ["launcher.files:report"] }
        #expect(bar.model.rows.map(\.id) == ["launcher.files:report"])
        bar.queryChanged("repl")
        #expect(bar.model.rows.map(\.id) == ["launcher.files:report"])   // still on screen for a moment
        bar.handle(.runPrimary)
        await drainMainActor()
        #expect(log.runs.isEmpty)                   // Return does not open the stale file
        bar.dropStaleSnapshots()                    // what the grace timer does (synchronous)
        #expect(bar.model.rows.isEmpty)
        await drainMainActor()
        #expect(log.runs.isEmpty)                   // nothing fresh to run either
    }

    @Test func aReturnOnAStaleRowRunsTheFreshRowWhenItArrives() async {
        let log = RunLog()
        let files = FixedProvider(id: "launcher.files")
        files.table["rep"] = [CommandItem(id: "launcher.files:report", title: "report.txt", score: 0.9, action: log.action("report"))]
        files.pending = ["repl"]
        let bar = makeBar([files])
        bar.staleGraceDuration = .seconds(600)
        bar.queryChanged("rep")
        await eventually { !bar.model.rows.isEmpty }
        bar.queryChanged("repl")
        bar.handle(.runPrimary)                     // queued, not swallowed
        await drainMainActor()
        #expect(log.runs.isEmpty)
        files.answer([CommandItem(id: "launcher.files:replay", title: "replay.mov", score: 0.9, action: log.action("replay"))])
        await eventually { !log.runs.isEmpty }
        #expect(log.runs == ["replay"])
    }

    @Test func staleRowsGoAfterTheGracePeriod() async {
        let files = FixedProvider(id: "launcher.files")
        files.table["a"] = [cmd("launcher.files:a", 0.9)]
        files.pending = ["ab"]
        let bar = makeBar([files])
        bar.staleGraceDuration = .milliseconds(10)
        bar.queryChanged("a")
        await eventually { !bar.model.rows.isEmpty }
        #expect(!bar.model.rows.isEmpty)
        bar.queryChanged("ab")
        await eventually { bar.model.rows.isEmpty }
        #expect(bar.model.rows.isEmpty)
    }

    @Test func freshRowsRunAsSoonAsTheyArrive() async {
        let log = RunLog()
        let files = FixedProvider(id: "launcher.files")
        files.table["rep"] = [CommandItem(id: "launcher.files:report", title: "report.txt", score: 0.9, action: log.action("report"))]
        files.table["repo"] = [CommandItem(id: "launcher.files:report", title: "report.txt", score: 0.9, action: log.action("report"))]
        let bar = makeBar([files])
        bar.staleGraceDuration = .seconds(600)
        bar.queryChanged("rep")
        await eventually { !bar.model.rows.isEmpty }
        bar.queryChanged("repo")
        bar.run(row: 0, secondary: nil)             // runs now, or as soon as "repo" answers
        await eventually { !log.runs.isEmpty }
        #expect(log.runs == ["report"])
    }

    @Test func aClickSelectsAndADoubleClickOpens() async {
        let log = RunLog()
        let items = [CommandItem(id: "launcher.apps:a", title: "A", score: 0.9, action: log.action("a")),
                     CommandItem(id: "launcher.apps:b", title: "B", score: 0.8, action: log.action("b"))]
        let bar = makeBar([FixedProvider(id: "launcher.apps", items: items)])
        bar.queryChanged("x")
        await drainMainActor()
        #expect(CommandBarClick.effect(clickCount: 1) == .select)
        #expect(CommandBarClick.effect(clickCount: 2) == .open)
        #expect(CommandBarClick.effect(clickCount: 3) == .select)
        CommandBarClick.handle(1, model: bar.model, clickCount: 1)
        await drainMainActor()
        #expect(bar.model.selection == 1)
        #expect(log.runs.isEmpty)
        CommandBarClick.handle(1, model: bar.model, clickCount: 2)
        await drainMainActor()
        #expect(log.runs == ["b"])
    }

    @Test func runRecordsUsageAndRunsTheAction() async {
        let usage = MemoryUsageStore()
        let log = RunLog()
        let item = CommandItem(id: "launcher.apps:notes", title: "Notes", score: 0.5, action: log.action("primary"),
                               secondary: [("Reveal", log.action("reveal"))])
        let bar = makeBar([FixedProvider(id: "launcher.apps", items: [item])], usage: usage)
        bar.queryChanged("no")
        await drainMainActor()
        bar.handle(.runPrimary)
        bar.handle(.runSecondary)
        await drainMainActor()
        #expect(log.runs == ["primary", "reveal"])
        #expect(usage.records.first?.count == 2)
    }

    @Test func shiftReturnPastesAnswersAndRunsMarkedSecondaries() async {
        var pasted: [String] = []
        let log = RunLog()
        let answer = cmd("launcher.units:km", 0.99, preview: .answer(kmCard))
        let snippet = CommandItem(id: "capture:snippet.sig", title: "Signature", score: 0.5, action: log.action("copy"),
                                  secondary: [("Edit", log.action("edit")), ("Paste", log.action("paste"))],
                                  secondaryInfo: [CommandActionInfo(symbol: "pencil"), CommandActionInfo(shortcut: ["⇧", "↩"])])
        let bar = makeBar([FixedProvider(id: "launcher.units", items: [answer]), FixedProvider(id: "capture", items: [snippet])])
        bar.pasteText = { pasted.append($0) }
        bar.queryChanged("12 km in mi")
        await drainMainActor()
        bar.handle(.pasteResult)
        await drainMainActor()
        #expect(pasted == ["7.456 mi"])
        bar.handle(.move(1))
        bar.handle(.pasteResult)
        await drainMainActor()
        #expect(log.runs == ["paste"])
    }

    @Test func actionPanelEntries() async {
        let usage = MemoryUsageStore()
        let file = cmd("launcher.files:report", 0.5, preview: .file(URL(fileURLWithPath: "/tmp/report.txt")),
                       secondary: [("Reveal in Finder", { _ in .dismiss }), ("Delete", { _ in .dismiss })],
                       secondaryInfo: [CommandActionInfo(), CommandActionInfo(symbol: "trash", shortcut: ["⌘", "⌫"], role: .destructive)])
        let bar = makeBar([FixedProvider(id: "launcher.files", items: [file])], usage: usage)
        // The pane opens by itself 120 ms after a file row is selected (a wall-clock dwell). On a busy
        // Mac that elapses mid-test and the entry reads "Hide details". This test is about the
        // entries, not the pane, so the pane stays closed.
        bar.detailPaneMode = .never
        bar.queryChanged("rep")
        await drainMainActor()
        let entries = bar.actionEntries(for: file, row: 0)
        #expect(entries.map(\.title) == ["Open", "Reveal in Finder", "Delete", "Copy title", "Show details", "Add to favorites"])
        #expect(entries[0].shortcut == ["↩"])
        #expect(entries[1].symbol == "folder")
        #expect(entries[1].shortcut == ["⌘", "↩"])
        #expect(entries[2].role == .destructive)
        #expect(entries[2].symbol == "trash")
        #expect(entries[3].shortcut == ["⌘", "C"])
        #expect(entries[4].shortcut == ["⌘", "Y"])
        entries[5].run()
        #expect(usage.records.first?.pinned == true)

        let answerEntries = bar.actionEntries(for: cmd("launcher.units:km", 0.99, preview: .answer(kmCard)), row: 0)
        #expect(answerEntries.map(\.title) == ["Copy", "Copy as Metres", "Copy as Feet", "Copy title"])

        bar.handle(.toggleActionPanel)
        #expect(bar.model.actionPanel.isOpen)
        bar.handle(.actionPanelType("del"))
        #expect(bar.model.actionPanel.filtered.map(\.title) == ["Delete"])
        bar.handle(.closeActionPanel)
        #expect(!bar.model.actionPanel.isOpen)
    }

    @Test func inlineSliderAdjustsSetsTicksAndToasts() async {
        let values = Box<[Double]>([])
        let control = CommandInlineControl.slider(value: 43.75, range: 0...100, step: 6.25, detents: [0, 50, 100],
                                                  format: { "\(Int($0.rounded()))%" }, set: { values.value.append($0) })
        let volume = cmd("control.audio:volume", 0.9, title: "Volume", accessory: .level(0.4375), control: control)
        let bar = makeBar([FixedProvider(id: "control.audio", items: [volume])])
        bar.queryChanged("vol")
        await drainMainActor()
        Haptics.isEnabled = true
        let ticks = Haptics.tickCount
        bar.handle(.focusControl)
        #expect(bar.model.controlFocused)
        bar.handle(.adjustControl(1))
        #expect(values.value == [50])
        #expect(Haptics.tickCount == ticks + 1)     // landed on the 50 detent
        #expect(bar.model.toast?.text == "Volume 50%")
        bar.handle(.adjustControl(4))
        #expect(values.value == [50, 75])
        bar.handle(.adjustControl(4))
        bar.handle(.adjustControl(4))
        #expect(values.value == [50, 75, 100])           // clamped; no repeat at the top
        bar.handle(.leaveControl)
        #expect(!bar.model.controlFocused)
    }

    @Test func inlineChoicesPick() async {
        let picked = Box<[Int]>([])
        let control = CommandInlineControl.choices(options: ["30 min", "1 h", "2 h"], selected: 0, pick: { picked.value.append($0) })
        let awake = cmd("control.awake:keep", 0.9, title: "Keep awake", control: control)
        let bar = makeBar([FixedProvider(id: "control.awake", items: [awake])])
        bar.queryChanged("awake")
        await drainMainActor()
        bar.handle(.focusControl)
        bar.handle(.adjustControl(1))
        bar.handle(.adjustControl(1))
        bar.handle(.adjustControl(1))
        #expect(picked.value == [1, 2])
        #expect(bar.model.toast?.text == "Keep awake: 2 h")
    }

    @Test func detailToggleIsPersisted() async {
        let settings = tempSettings()
        let bar = makeBar([FixedProvider(id: "launcher.files", items: [cmd("launcher.files:a", 0.5, preview: .file(URL(fileURLWithPath: "/tmp")))])])
        bar.settings = settings
        bar.detailPaneMode = .always
        bar.queryChanged("a")
        await drainMainActor()
        #expect(bar.model.detailOpen)
        bar.handle(.toggleDetail)
        #expect(!bar.model.detailOpen)
        #expect(settings.get(.launcherDetailPane) == .never)
        bar.handle(.toggleDetail)
        #expect(bar.model.detailOpen)
        #expect(settings.get(.launcherDetailPane) == .auto)
    }

    @Test func detailOpensAfterTheDwellAndAnswersNeverOpenIt() async throws {
        let bar = makeBar([FixedProvider(id: "launcher.files", items: [cmd("launcher.files:a", 0.5, preview: .file(URL(fileURLWithPath: "/tmp")))]),
                           FixedProvider(id: "launcher.units", items: [cmd("launcher.units:km", 0.99, preview: .answer(kmCard))])])
        bar.queryChanged("a")
        await drainMainActor()
        #expect(!bar.model.detailOpen)                    // the answer is selected
        bar.handle(.move(1))
        #expect(!bar.model.detailOpen)                    // not before the dwell
        try await Task.sleep(for: .milliseconds(250))
        #expect(bar.model.detailOpen)
        bar.handle(.move(-1))
        #expect(bar.model.detailOpen)                     // stays open; content follows
    }

    @Test func completionReplacesTheQuery() async {
        let dim = cmd("control.dim:dim", 0.9, title: "Dim display", completion: "dim ")
        let bar = makeBar([FixedProvider(id: "control.dim", items: [dim])])
        bar.queryChanged("di")
        await drainMainActor()
        bar.handle(.acceptCompletion)
        #expect(bar.model.query == "dim ")
    }

    @Test func realPanelShowsAndClosesClean() async {
        _ = NSApplication.shared
        let bar = makeBar([FixedProvider(id: "launcher.apps", items: [cmd("launcher.apps:a", 0.5)])])
        bar.show(prefill: "a")
        // This test is about showing and closing, not about losing key. The panel is a real key window, and in
        // the full parallel run another test's panel taking key made it resign and close (isVisible false, no rows).
        // Losing key is covered on its own in FloatingPanelExitTests.
        (bar.field?.window as? FloatingPanel)?.closesOnResignKey = false
        await drainMainActor()
        #expect(bar.isVisible)
        #expect(bar.field?.stringValue == "a")
        #expect(bar.model.rows.count == 1)
        bar.hide()
        #expect(!bar.isVisible)
        #expect(bar.model.sections.isEmpty)
        #expect(bar.model.query == "")
    }

    @Test func clearFieldEmptiesTheQuery() async {
        let bar = makeBar([FixedProvider(id: "launcher.apps", items: [cmd("launcher.apps:a", 0.5)])])
        bar.queryChanged("abc")
        bar.handle(.clearField)
        #expect(bar.model.query == "")
        #expect(bar.model.queryIsEmpty)
    }
}

@MainActor @Suite struct CommandBarRulesTests {
    @Test func modeGlyph() {
        #expect(CommandBarRules.modeGlyph(query: "", top: nil) == "magnifyingglass")
        #expect(CommandBarRules.modeGlyph(query: "=", top: nil) == "equal")
        #expect(CommandBarRules.modeGlyph(query: ":fire", top: nil) == "face.smiling")
        #expect(CommandBarRules.modeGlyph(query: ";sig", top: nil) == "text.quote")
        #expect(CommandBarRules.modeGlyph(query: "?big", top: nil) == "line.3.horizontal.decrease")
        #expect(CommandBarRules.modeGlyph(query: "12 km in mi", top: cmd("launcher.units:km", 0.99, preview: .answer(kmCard))) == "equal")
        let timer = cmd("time.commands:timer", 0.95, icon: .symbol("timer"), completion: "timer ")
        #expect(CommandBarRules.modeGlyph(query: "timer 5", top: timer) == "timer")
        #expect(CommandBarRules.modeGlyph(query: "ti", top: timer) == "magnifyingglass")
    }

    @Test func modeChip() {
        #expect(CommandBarRules.modeChip(query: ":fire") == "Emoji")
        #expect(CommandBarRules.modeChip(query: ";") == "Snippets")
        #expect(CommandBarRules.modeChip(query: "?x") == "Live query")
        #expect(CommandBarRules.modeChip(query: "=") == "History")
        #expect(CommandBarRules.modeChip(query: "safari") == nil)
    }

    @Test func completionGhost() {
        #expect(CommandBarRules.completionGhost(query: "di", completion: "dim ") == "m ")
        #expect(CommandBarRules.completionGhost(query: "DI", completion: "dim ") == "m ")
        #expect(CommandBarRules.completionGhost(query: "dim ", completion: "dim ") == nil)
        #expect(CommandBarRules.completionGhost(query: "x", completion: "dim ") == nil)
        #expect(CommandBarRules.completionGhost(query: "", completion: "dim ") == nil)
        #expect(CommandBarRules.completionGhost(query: "di", completion: nil) == nil)
    }

    @Test func targetChipRule() {
        #expect(CommandBarRules.actsOnTargetApp(cmd("windows.commands:left", 0.5)))
        #expect(CommandBarRules.actsOnTargetApp(cmd("launcher.units:km", 0.5, preview: .answer(kmCard))))
        #expect(CommandBarRules.actsOnTargetApp(cmd("launcher.emoji:🔥", 0.5)))
        #expect(CommandBarRules.actsOnTargetApp(cmd("capture:snippet.sig", 0.5)))
        #expect(!CommandBarRules.actsOnTargetApp(cmd("control.audio:volume", 0.5)))
        #expect(!CommandBarRules.actsOnTargetApp(cmd("launcher.apps:safari", 0.5)))
    }

    @Test func primaryTitles() {
        #expect(CommandBarRules.primaryTitle(cmd("launcher.apps:a", 0.5)) == "Open")
        #expect(CommandBarRules.primaryTitle(cmd("launcher.units:a", 0.5, preview: .answer(kmCard))) == "Copy")
        #expect(CommandBarRules.primaryTitle(cmd("launcher.emoji:a", 0.5)) == "Paste")
        #expect(CommandBarRules.primaryTitle(cmd("windows.commands:a", 0.5)) == "Run")
        #expect(CommandBarRules.primaryTitle(cmd("claude.ask:a", 0, fallback: true)) == "Ask")
    }

    @Test func matchedOffsets() {
        #expect(CommandBarRules.matchedOffsets(query: "saf", title: "Safari") == [0, 1, 2])
        #expect(CommandBarRules.matchedOffsets(query: "", title: "Safari").isEmpty)
        #expect(CommandBarRules.matchedOffsets(query: "zz", title: "Safari").isEmpty)
        #expect(!CommandBarRules.matchedOffsets(query: "wl", title: "Window: left half").isEmpty)
    }

    @Test func emojiTitleParts() {
        let fire = cmd("launcher.emoji:🔥", 0.5, title: "🔥  fire")
        #expect(CommandBarRules.emojiGlyph(fire) == "🔥")
        #expect(CommandBarRules.emojiName(fire) == "fire")
    }

    @Test func colourContrast() {
        #expect(abs(CommandColorPreview.contrastRatio(r: 0, g: 0, b: 0, against: 1) - 21) < 0.01)
        #expect(abs(CommandColorPreview.contrastRatio(r: 1, g: 1, b: 1, against: 1) - 1) < 0.01)
    }

    @Test func appRunningText() {
        #expect(CommandAppFacts.runningText(running: false, windows: 3) == "Not running")
        #expect(CommandAppFacts.runningText(running: true, windows: 0) == "Running")
        #expect(CommandAppFacts.runningText(running: true, windows: 1) == "Running · 1 window")
        #expect(CommandAppFacts.runningText(running: true, windows: 3) == "Running · 3 windows")
    }

    @Test func fileFactsAndTextTypes() async {
        let url = URL(fileURLWithPath: #filePath)
        let facts = await CommandFileFacts.load(url)
        #expect(facts.name == "CommandBarControllerTests.swift")
        #expect(facts.isText)
        #expect(facts.rows.contains { $0.label == "Size" })
        let head = await CommandFileFacts.head(of: url, limit: 64)
        #expect(head?.utf8.count ?? 0 <= 64)
        #expect(CommandTextPreview.language(forExtension: "swift") == "swift")
        #expect(CommandTextPreview.language(forExtension: "md") == "")
        #expect(CommandFileFacts.abbreviatedPath(FileManager.default.homeDirectoryForCurrentUser.path + "/Documents") == "~/Documents")
    }

    @Test func cheatSheetRowShowsItsShortcut() {
        let provider = CheatSheetCommandProvider {}
        #expect(provider.item(for: "keys")?.accessory == nil)
        provider.shortcut = { ["⌃⌥K"] }
        #expect(provider.item(for: "keys")?.accessory == .shortcut(["⌃⌥K"]))
    }
}
