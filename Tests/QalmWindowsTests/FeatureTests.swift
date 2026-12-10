import AppKit
import CoreGraphics
import QalmCore
import Testing
@testable import QalmWindows

@MainActor @Suite struct WindowsFeatureTests {
    let harness = FeatureHarness()
    let window = FakeWindow(rect(100, 100, 800, 600))
    let windowProvider: FakeWindowProvider
    let presenter = FakePresenter()
    let switchable = [FakeSwitchable("a"), FakeSwitchable("b")]
    let layoutWindows = FakeLayoutEnumerator()
    let prompter = FakeNamePrompter()
    let ghost = FakeGhost()
    let picker = FakePickerPresenter()
    let directory = temporaryDirectory()
    var beeps = BeepCounter()

    @MainActor final class BeepCounter {
        var count = 0
    }

    init() {
        windowProvider = FakeWindowProvider(window)
    }

    func makeFeature(screens: [ScreenInfo] = Layouts.single) -> WindowsFeature {
        let all = rows(["a", "b"])
        let beeps = self.beeps
        return WindowsFeature(
            context: harness.context, windows: windowProvider, screens: FakeScreens(screens),
            enumerator: FakeEnumerator([(all[0], switchable[0]), (all[1], switchable[1])]),
            layoutEnumerator: layoutWindows, presenter: presenter, modifiers: FakeModifiers(held: true),
            layoutStore: WindowLayoutStore(directory: directory), namePrompter: prompter,
            ghost: ghost, pickerPresenter: picker,
            beep: { beeps.count += 1 })
    }

    @Test func declaresEveryHotkeyWithV2Defaults() {
        _ = makeFeature()
        let byID = Dictionary(uniqueKeysWithValues: harness.hotkeys.descriptors.map { ($0.id.rawValue, $0) })
        #expect(byID.count == 19)           // 15 placements, restore, switcher, switcher back, picker
        #expect(harness.hotkeys.descriptors.allSatisfy { $0.feature == .windows })
        let expected: [String: String] = [
            "windows.switcher": "⌃⌥Tab", "windows.switcherBack": "⌃⌥⇧Tab",
            "windows.leftHalf": "⌃⌥←", "windows.rightHalf": "⌃⌥→",
            "windows.topHalf": "⌃⌥↑", "windows.bottomHalf": "⌃⌥↓",
            "windows.maximize": "⌃⌥Return", "windows.center": "⌃⌥C",
        ]
        for (id, display) in expected {
            let combo = KeyCombo(string: display)
            #expect(combo != nil, "unparsable \(display)")
            #expect(byID[id]?.defaultCombo == combo, "\(id)")
        }
        // Spec key codes.
        #expect(byID["windows.switcher"]?.defaultCombo?.keyCode == 48)
        #expect(byID["windows.maximize"]?.defaultCombo?.keyCode == 36)
        #expect(byID["windows.center"]?.defaultCombo?.keyCode == 8)
        // Declared, command-bar only: no default.
        let unbound = ["topLeft", "topRight", "bottomLeft", "bottomRight", "firstThird", "centerThird",
                       "lastThird", "nextDisplay", "previousDisplay", "restore", "picker"]
        for name in unbound {
            let descriptor = byID["windows.\(name)"]
            #expect(descriptor != nil, "windows.\(name) is not declared")
            #expect(descriptor?.defaultCombo == nil, "windows.\(name) must have no default")
        }
        #expect(byID["windows.restore"]?.title == "Restore window")
    }

    @Test func hotkeysDoNothingUntilStarted() {
        let feature = makeFeature()
        harness.hotkeys.fire("windows.maximize")
        #expect(window.calls.isEmpty)
        feature.start()
        harness.hotkeys.fire("windows.maximize")
        #expect(window.current == rect(0, 37, 1470, 849))
        feature.stop()
        window.current = rect(5, 5, 100, 100)
        harness.hotkeys.fire("windows.maximize")
        #expect(window.current == rect(5, 5, 100, 100))
    }

    @Test func refusedSnapBeeps() {
        let feature = makeFeature()
        feature.start()
        window.isFullScreen = true
        harness.hotkeys.fire("windows.leftHalf")
        #expect(beeps.count == 1)
        harness.hotkeys.fire("windows.nextDisplay")
        #expect(beeps.count == 2)
        #expect(window.calls.isEmpty)
        #expect(harness.context.activities.current.isEmpty)
    }

    @Test func withoutAccessibilityOpensOnboardingOnceAndDoesNothingElse() async {
        harness.permissions.accessibility = .denied
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.leftHalf")
        harness.hotkeys.fire("windows.switcher")
        harness.hotkeys.fire("windows.maximize")
        for _ in 0..<5 { await Task.yield() }
        #expect(harness.navigator.onboardingRequests == [.accessibility])
        #expect(harness.navigator.settingsRequests.isEmpty)
        #expect(harness.confirm.requests.isEmpty)
        #expect(beeps.count == 1)                       // press 2 shows the notice, press 3 only beeps
        #expect(harness.notices.shown.count == 1)
        #expect(window.calls.isEmpty)
        #expect(presenter.showCount == 0)
    }

    @Test func switcherHotkeysDriveSwitcherAndStopClosesIt() {
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.switcher")
        #expect(presenter.showCount == 1)
        harness.hotkeys.fire("windows.switcherBack")
        feature.stop()
        #expect(presenter.hideCount >= 1)
        #expect(switchable.allSatisfy { $0.focusCount == 0 })
    }

    @Test func snapHotkeysAreSuspendedWhileTheSwitcherIsOpen() {
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.switcher")
        #expect(presenter.showCount == 1)
        let before = window.current
        // ⌃⌥← / ⌃⌥C / ⌃⌥Return belong to the switcher now: nothing snaps behind the open list.
        harness.hotkeys.fire("windows.leftHalf")
        harness.hotkeys.fire("windows.restore")
        #expect(presenter.hideCount == 0)               // still open
        #expect(window.calls.isEmpty)
        #expect(window.current == before)
        #expect(beeps.count == 0)
    }

    @Test func reboundHotkeysForwardByTheirKey() {
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.states["windows.topLeft"] = .active(KeyCombo(keyCode: KeyCode.j, modifiers: [.control, .option]))
        harness.hotkeys.fire("windows.switcher")
        harness.hotkeys.fire("windows.topLeft")
        #expect(presenter.lastModel?.session?.filter == "j")
        #expect(window.calls.isEmpty)
    }

    @Test func refusalNoticesLeaveByThemselves() async throws {
        let feature = makeFeature()
        feature.noticeSleep = { _ in }
        feature.start()
        window.isFullScreen = true
        harness.hotkeys.fire("windows.leftHalf")
        for _ in 0..<10 { await Task.yield() }
        #expect(harness.notices.shown.count == 1)
        #expect(harness.notices.dismissed.contains("windows.refused"))
    }

    @Test func centerHotkeyTypesACInTheSwitcherFilter() {
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.switcher")
        harness.hotkeys.fire("windows.center")
        #expect(presenter.lastModel?.session?.filter == "c")
        #expect(window.calls.isEmpty)
    }

    @Test func snapHotkeysWorkAgainAfterTheSwitcherCloses() {
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.switcher")
        feature.stop()
        feature.start()
        harness.hotkeys.fire("windows.leftHalf")
        #expect(window.current == rect(0, 37, 735, 849))
    }

    @Test func aRefusedSnapSaysWhyInPlainWords() throws {
        let feature = makeFeature()
        feature.start()
        window.isFullScreen = true
        harness.hotkeys.fire("windows.leftHalf")
        let notice = try #require(harness.notices.shown.last)
        #expect(notice.message == "Full-screen windows can't be moved. Leave full screen first.")
        window.isFullScreen = false
        window.canSetSize = false
        window.canSetPosition = false
        harness.hotkeys.fire("windows.leftHalf")
        #expect(harness.notices.shown.last?.message == "This window can't be resized.")
    }

    @Test func everyRefusalReadsAsASentenceWithNoCodeWord() {
        let all: [SnapRefusal] = [.noFocusedWindow, .fullScreen, .notSettable, .noScreen, .singleDisplay, .noRestoreFrame]
        for reason in all {
            #expect(reason.message.hasSuffix("."))
            #expect(!reason.message.contains("notSettable") && !reason.message.contains("Could not"))
        }
    }

    @Test func verbRefusalUsesThePlainSentence() {
        let feature = makeFeature()
        feature.start()
        window.isFullScreen = true
        #expect(feature.snapVerb(choice: "leftHalf")
                == .failed("Full-screen windows can't be moved. Leave full screen first."))
    }

    @Test func withoutAccessibilityTheNoticeAppearsOnceWithAnOpenSettingsButton() throws {
        harness.permissions.accessibility = .denied
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.leftHalf")
        #expect(harness.notices.shown.isEmpty)          // the first press opens onboarding only
        #expect(harness.navigator.onboardingRequests == [.accessibility])
        harness.hotkeys.fire("windows.leftHalf")
        harness.hotkeys.fire("windows.leftHalf")
        #expect(harness.notices.shown.count == 1)
        let notice = try #require(harness.notices.shown.first)
        #expect(notice.message == "qalm needs Accessibility to move windows.")
        #expect(notice.actions.map(\.title) == ["Open Settings"])
        notice.actions[0].run()
        #expect(harness.permissions.settingsOpened == [.accessibility])
    }

    @Test func publicSurface() {
        let feature = makeFeature()
        #expect(WindowsFeature.id == .windows)
        #expect(feature.commandProviders.count == 1)
        #expect(feature.commandProviders.first?.id == "windows.commands")
        #expect(feature.commandProviders.first?.feature == .windows)
        #expect(feature.menuItems().isEmpty)   // nothing until it runs
        #expect(feature.makeSettingsView() != nil)
    }

    @Test func everyUnboundWindowsHotkeyHasAWordTheProviderAnswers() throws {
        let feature = makeFeature()
        let provider = try #require(feature.commandProviders.first as? WindowCommandsProvider)
        let unbound = harness.hotkeys.descriptors.filter { $0.defaultCombo == nil }
        #expect(!unbound.isEmpty)
        for descriptor in unbound {
            let word = try #require(CheatSheet.commandBarWord(for: descriptor.id))
            #expect(!provider.items(matching: word).isEmpty, "\(descriptor.id): \(word)")
        }
    }

    @Test func menuOffersArrangeAndRestoreWhileRunning() {
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.states[WindowsFeature.pickerID] = .conflict(KeyCombo(keyCode: 0, modifiers: [.control]), .registrationFailed(osStatus: -9878))
        let items = feature.menuItems()
        #expect(items.map(\.title).first == "Arrange Window")
        #expect(items.contains { $0.title.hasPrefix("Restore Window") })
        // The conflicted one still works and says why it has no shortcut.
        #expect(items[0].subtitle == MenuShortcut.note(for: .registrationFailed(osStatus: -9878)))
        #expect(items[0].isEnabled && items[0].action != nil && items[0].target != nil)
        feature.stop()
    }

    // MARK: - Acceptance 2.9 item 6, through the hotkeys

    @Test func acceptanceLeftThriceUpTwiceMaximizeTwice() {
        let feature = makeFeature()
        feature.start()
        let original = window.current
        var widths: [CGFloat] = []
        for _ in 0..<4 {
            harness.hotkeys.fire("windows.leftHalf")
            widths.append(window.current.width)
        }
        #expect(widths == [735, 980, 490, 735])

        harness.hotkeys.fire("windows.topHalf")
        let top = window.current
        harness.hotkeys.fire("windows.topHalf")
        #expect(window.current == top)
        #expect(top == rect(0, 37, 1470, 425))

        // Maximize from the top half, then again: back to the frame before the first snap.
        harness.hotkeys.fire("windows.maximize")
        #expect(window.current == rect(0, 37, 1470, 849))
        harness.hotkeys.fire("windows.maximize")
        #expect(SnapGeometry.matches(window.current, original, tolerance: 1))
    }

    @Test func maximizeTwiceReturnsToOriginalFrame() {
        let feature = makeFeature()
        feature.start()
        let original = window.current
        harness.hotkeys.fire("windows.maximize")
        harness.hotkeys.fire("windows.maximize")
        #expect(SnapGeometry.matches(window.current, original, tolerance: 1))
    }

    @Test func restoreHotkeyPutsTheWindowBack() {
        let feature = makeFeature()
        feature.start()
        let original = window.current
        harness.hotkeys.fire("windows.restore")                 // nothing to restore yet
        #expect(beeps.count == 1)
        harness.hotkeys.fire("windows.bottomRight")
        #expect(window.current != original)
        harness.hotkeys.fire("windows.restore")
        #expect(window.current == original)
        #expect(beeps.count == 1)
    }

    // MARK: - Activity

    @Test func successfulSnapPostsActivity() throws {
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.maximize")
        let activity = try #require(harness.context.activities.current.first { $0.id == "windows.snapped" })
        #expect(activity.kind == .windowSnap)
        #expect(activity.lifetime == .transient(seconds: 2))
        #expect(activity.title == "Maximize")
        #expect(activity.readout == .text("1470x849"))
        #expect(activity.glyph == ActivityGlyph(symbol: "rectangle.split.2x1", tint: .accent))
        // Same id: the next snap replaces it in place.
        harness.hotkeys.fire("windows.leftHalf")
        #expect(harness.context.activities.current.filter { $0.id == "windows.snapped" }.count == 1)
        #expect(harness.context.activities.current.first?.title == "Left Half")
        #expect(harness.context.activities.current.first?.readout == .text("735x849"))
    }

    @Test func largeSizeStaysWithinReadoutLimit() throws {
        let feature = makeFeature(screens: Layouts.sideBySide)
        window.current = rect(1600, 100, 800, 600)              // on the external display
        feature.start()
        harness.hotkeys.fire("windows.maximize")                // 2560 x 1416
        let activity = try #require(harness.context.activities.current.first)
        #expect(activity.readout == .none)
        if case .text(let text) = activity.readout {
            #expect(text.count <= Activity.maxReadoutCharacters)
        }
        #expect(activity.subtitle == "2560 x 1416 pt")
    }

    // MARK: - Verbs

    @Test func verbsRegisteredOnStartAndRemovedOnStop() throws {
        let feature = makeFeature()
        #expect(harness.context.verbs.verb("windows.snap") == nil)
        feature.start()
        let snap = harness.context.verbs.verb("windows.snap")
        let apply = harness.context.verbs.verb("windows.applyLayout")
        #expect(snap?.feature == .windows)
        #expect(apply?.feature == .windows)
        #expect(snap?.effect([:]) == .benign)
        #expect(apply?.effect([:]) == .benign)
        #expect(apply?.parameters.map(\.name) == ["name"])
        try VerbSignatureSync.check(harness.context.verbs.all.filter { $0.feature == .windows }, prefix: "windows.")
        if case .text = apply?.parameters.first?.kind {} else { Issue.record("name is a text parameter") }
        guard case .choice(let choices)? = snap?.parameters.first?.kind else {
            Issue.record("action is a choice parameter")
            return
        }
        #expect(Set(SnapAction.allCases.map(\.rawValue)).isSubset(of: Set(choices)))
        feature.stop()
        #expect(harness.context.verbs.verb("windows.snap") == nil)
        #expect(harness.context.verbs.verb("windows.applyLayout") == nil)
    }

    @Test func snapVerbPlacesTheFocusedWindow() async throws {
        let feature = makeFeature()
        feature.start()
        let verb = try #require(harness.context.verbs.verb("windows.snap"))
        let outcome = await verb.run(["action": .choice("rightHalf")], VerbContext(initiator: .user))
        #expect(outcome == .done("Right Half: 735 x 849 pt"))
        #expect(window.current == rect(735, 37, 735, 849))
        let restored = await verb.run(["action": .choice("restore")], VerbContext(initiator: .user))
        #expect(restored == .done("Restore: 800 x 600 pt"))
        #expect(window.current == rect(100, 100, 800, 600))
        let nothing = await verb.run(["action": .choice("restore")], VerbContext(initiator: .user))
        guard case .failed = nothing else {
            Issue.record("restoring twice must fail")
            return
        }
        let bad = await verb.run(["action": .choice("sideways")], VerbContext(initiator: .user))
        guard case .failed = bad else {
            Issue.record("unknown placement must fail")
            return
        }
        #expect(beeps.count == 0)           // verbs never beep
    }

    @Test func verbsFailWithoutAccessibilityAndDoNotPrompt() async throws {
        harness.permissions.accessibility = .denied
        let feature = makeFeature()
        feature.start()
        let snap = try #require(harness.context.verbs.verb("windows.snap"))
        let outcome = await snap.run(["action": .choice("maximize")], VerbContext(initiator: .automation(ruleID: "r")))
        guard case .failed(let message) = outcome else {
            Issue.record("expected a failure")
            return
        }
        #expect(message.contains("Accessibility"))
        #expect(window.calls.isEmpty)
        #expect(harness.navigator.onboardingRequests.isEmpty)
    }

    @Test func applyLayoutVerbMovesWindowsAndReportsMissingLayout() async throws {
        let feature = makeFeature()
        feature.start()
        let editor = layoutWindows.add("com.example.editor", rect(100, 100, 800, 600))
        let layout = WindowLayout(
            name: "Desk", signature: LayoutMath.signature(ScreenGeometry.axScreens(Layouts.single)),
            windows: [LayoutWindow(bundleID: "com.example.editor", order: 0, display: .builtIn,
                                   frame: LayoutFrame(x: 0, y: 0, width: 0.5, height: 1))],
            savedAt: nil)
        feature.layoutStore.save(layout)
        let verb = try #require(harness.context.verbs.verb("windows.applyLayout"))
        let description = await verb.describe(["name": .text("desk")])
        #expect(description.contains("Desk"))
        let outcome = await verb.run(["name": .text("desk")], VerbContext(initiator: .user))
        #expect(outcome == .done("Moved 1 window"))
        #expect(editor.current == rect(0, 37, 735, 849))
        let missing = await verb.run(["name": .text("Nope")], VerbContext(initiator: .user))
        guard case .failed = missing else {
            Issue.record("a missing layout must fail")
            return
        }
    }

    // MARK: - Command bar

    @Test func commandBarRowActsOnTheTargetAppsWindow() async throws {
        let feature = makeFeature()
        feature.start()
        let target = NSRunningApplication.current
        let other = FakeWindow(rect(50, 50, 640, 480))
        windowProvider.windowsByPID[target.processIdentifier] = other
        let provider = try #require(feature.commandProviders.first as? WindowCommandsProvider)
        let item = try #require(provider.items(matching: "Top Left Quarter").first { $0.id.hasSuffix(":topLeft") })
        let context = CommandContext(query: CommandQuery(text: "Top Left Quarter", sequence: 1),
                                     host: FakeCommandBar(), targetApp: target)
        let outcome = await item.action(context)
        guard case .dismiss = outcome else {
            Issue.record("expected dismiss")
            return
        }
        #expect(other.current == rect(0, 37, 735, 425))
        #expect(window.calls.isEmpty)                       // the frontmost window was not touched
        #expect(windowProvider.requestedPIDs.last == target.processIdentifier)
    }

    @Test func commandBarRowsRespectAccessibility() async throws {
        harness.permissions.accessibility = .denied
        let feature = makeFeature()
        feature.start()
        let provider = try #require(feature.commandProviders.first as? WindowCommandsProvider)
        let item = try #require(provider.items(matching: "maximize").first { $0.id.hasSuffix(":maximize") })
        let context = CommandContext(query: CommandQuery(text: "maximize", sequence: 1), host: FakeCommandBar(),
                                     targetApp: nil)
        _ = await item.action(context)
        #expect(window.calls.isEmpty)
        #expect(harness.navigator.onboardingRequests == [.accessibility])
    }

    func bar(_ text: String = "", _ sequence: UInt64 = 1) -> CommandContext {
        CommandContext(query: CommandQuery(text: text, sequence: sequence), host: FakeCommandBar(), targetApp: nil)
    }

    func results(_ provider: WindowCommandsProvider, _ text: String) async -> [CommandItem] {
        var last: [CommandItem] = []
        for await snapshot in provider.results(for: CommandQuery(text: text, sequence: 1)) { last = snapshot }
        return last
    }

    @Test func saveLayoutCommandRecordsThenNamesInTheBarAndSaves() async throws {
        let feature = makeFeature()
        feature.start()
        layoutWindows.add("com.example.editor", rect(0, 37, 735, 849))
        layoutWindows.add("com.example.mail", rect(735, 37, 735, 849))
        let provider = try #require(feature.commandProviders.first as? WindowCommandsProvider)
        let item = try #require(provider.items(matching: "save window layout").first { $0.id.hasSuffix(":saveLayout") })
        guard case .replaceQuery(let query) = await item.action(bar("save")) else {
            Issue.record("expected replaceQuery")
            return
        }
        #expect(query == "save layout ")
        #expect(prompter.suggestions.isEmpty)                    // no alert from the bar
        #expect(feature.pendingLayout?.windows.count == 2)
        // Windows moved after the capture do not change what is saved.
        layoutWindows.entries[0].window.current = rect(5, 5, 100, 100)
        let row = try #require(await results(provider, "save layout Desk").first)
        #expect(row.title == "Save layout as ‘Desk’")
        guard case .dismiss = await row.action(bar("save layout Desk", 2)) else {
            Issue.record("expected dismiss")
            return
        }
        let saved = try #require(feature.layoutStore.layout(named: "Desk"))
        #expect(saved.windows.count == 2)
        #expect(saved.windows[0].frame == LayoutFrame(x: 0, y: 0, width: 0.5, height: 1))
        #expect(feature.pendingLayout == nil)
        // The new layout is offered as a command right away.
        #expect(provider.items(matching: "Layout: Desk").contains { $0.title == "Layout: Desk" })
    }

    @Test func saveLayoutWithNoWindowsBeepsAndDoesNotAsk() async throws {
        let feature = makeFeature()
        feature.start()
        let provider = try #require(feature.commandProviders.first as? WindowCommandsProvider)
        let item = try #require(provider.items(matching: "save window layout").first { $0.id.hasSuffix(":saveLayout") })
        guard case .keepOpen = await item.action(bar("save")) else {
            Issue.record("expected keepOpen")
            return
        }
        #expect(beeps.count == 1)
        #expect(prompter.suggestions.isEmpty)
        #expect(feature.pendingLayout == nil)
    }

    @Test func menuPathStillUsesThePrompter() async throws {
        let feature = makeFeature()
        feature.start()
        layoutWindows.add("com.example.editor", rect(0, 37, 735, 849))
        prompter.answer = "Menu"
        await feature.saveLayoutInteractively()
        #expect(prompter.suggestions == ["Layout 1"])
        #expect(feature.layoutStore.layout(named: "Menu") != nil)
        prompter.answer = nil
        await feature.saveLayoutInteractively()
        #expect(feature.layoutStore.layouts.count == 1)
    }

    // MARK: - Snap ghost

    @Test func placedSnapShowsTheGhostFromThePreSnapFrame() {
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.leftHalf")
        #expect(ghost.shown == [FakeGhost.Shown(from: rect(100, 100, 800, 600), to: rect(0, 37, 735, 849), delay: 0)])
        // Cycling retargets: each press is one show call, never a queue.
        harness.hotkeys.fire("windows.leftHalf")
        #expect(ghost.shown.count == 2)
        #expect(ghost.shown[1].from == rect(0, 37, 735, 849))
        #expect(ghost.shown[1].to == rect(0, 37, 980, 849))
    }

    @Test func refusalBeepsWithoutAGhost() {
        window.isFullScreen = true
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.leftHalf")
        #expect(beeps.count == 1)
        #expect(ghost.shown.isEmpty)
    }

    @Test func ghostSettingOffShowsNothing() {
        harness.settings.set(.windowsSnapGhost, false)
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.maximize")
        #expect(window.current == rect(0, 37, 1470, 849))
        #expect(ghost.shown.isEmpty)
    }

    @Test func layoutApplyShowsOneGhostPerMovedWindowStaggered() async throws {
        let feature = makeFeature()
        feature.start()
        var windows: [FakeWindow] = []
        for i in 0..<14 { windows.append(layoutWindows.add("com.example.app\(i)", rect(CGFloat(i * 10), 100, 400, 300))) }
        let layout = WindowLayout(name: "Grid", signature: "s", windows: (0..<14).map {
            LayoutWindow(bundleID: "com.example.app\($0)", order: 0, display: .builtIn,
                         frame: LayoutFrame(x: 0, y: 0, width: 0.5, height: 1))
        }, savedAt: nil)
        feature.layoutStore.save(layout)
        feature.applyLayout(named: "Grid")
        #expect(ghost.shown.count == 12)                          // at most 12
        #expect(ghost.shown.map(\.delay) == (0..<12).map { Double($0) * 0.02 })
        #expect(ghost.shown[0].from == rect(0, 100, 400, 300))
        #expect(ghost.shown[0].to == rect(0, 37, 735, 849))
    }

    @Test func stopHidesTheGhostAndThePicker() {
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.picker")
        #expect(picker.isVisible)
        feature.stop()
        #expect(ghost.hideCount == 1)
        #expect(!picker.isVisible)
        #expect(feature.picker == nil)
    }

    // MARK: - Snap picker

    @Test func pickerHotkeyOpensOnTheFocusedWindowAndKeysUseTheCommandPath() throws {
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.picker")
        let controller = try #require(picker.shown.first)
        #expect(controller.pid == nil)
        controller.handle(.left)
        controller.handle(.left)
        #expect(window.current == rect(0, 37, 980, 849))
        #expect(ghost.shown.count == 2)                          // the same path as the hotkeys
        #expect(harness.activities.current.contains { $0.id == "windows.snapped" })
        controller.handle(.escape)
        #expect(SnapGeometry.matches(window.current, rect(100, 100, 800, 600), tolerance: 1))
        #expect(!picker.isVisible)
        // A second press while open closes it.
        harness.hotkeys.fire("windows.picker")
        #expect(picker.isVisible)
        harness.hotkeys.fire("windows.picker")
        #expect(!picker.isVisible)
    }

    @Test func pickerFromTheBarTargetsTheAppThatWasFrontmost() throws {
        let other = FakeWindow(rect(300, 300, 400, 300))
        windowProvider.windowsByPID[42] = other
        let feature = makeFeature()
        feature.start()
        feature.openPicker(targetPID: 42)
        let controller = try #require(picker.shown.first)
        controller.handle(.character("m"))
        #expect(other.current == rect(0, 37, 1470, 849))
        #expect(window.current == rect(100, 100, 800, 600))
    }

    @Test func pickerWithoutAccessibilityOnlyPrompts() {
        harness.permissions.accessibility = .denied
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.picker")
        #expect(picker.shown.isEmpty)
        #expect(harness.navigator.onboardingRequests == [.accessibility])
        harness.hotkeys.fire("windows.picker")
        #expect(beeps.count == 0)                       // the second press shows the notice
        #expect(harness.notices.shown.count == 1)
        harness.hotkeys.fire("windows.picker")
        #expect(beeps.count == 1)
        #expect(picker.shown.isEmpty)
    }

    @Test func pickerWithNoWindowBeeps() {
        windowProvider.window = nil
        let feature = makeFeature()
        feature.start()
        harness.hotkeys.fire("windows.picker")
        #expect(picker.shown.isEmpty)
        #expect(beeps.count == 1)
    }

    // MARK: - Shortcut titles and the Keys list

    @Test func shortcutTitlesAreSentenceCase() {
        for action in SnapAction.allCases {
            let title = action.shortcutTitle
            #expect(title.first?.isUppercase == true, "\(title)")
            #expect(title.dropFirst() == title.dropFirst().lowercased(), "\(title)")
        }
        #expect(SnapAction.topLeft.shortcutTitle == "Top left quarter")
        #expect(SnapAction.nextDisplay.shortcutTitle == "Move to next display")
    }

    @Test func theKeysListComesFromTheRegistry() {
        func entry(_ id: HotkeyID, _ title: String, _ feature: FeatureID, _ state: HotkeyState) -> (descriptor: HotkeyDescriptor, state: HotkeyState) {
            (HotkeyDescriptor(id: id, title: title, feature: feature, defaultCombo: nil), state)
        }
        let rebound = KeyCombo(keyCode: KeyCode.c, modifiers: [.control, .option])
        let list = WindowsSettings.shortcutList([
            entry("windows.topLeft", "Top left quarter", .windows, .active(rebound)),
            entry("windows.restore", "Restore window", .windows, .unbound),
            entry("windows.center", "Center", .windows, .conflict(rebound, .duplicateInQalm("windows.topLeft"))),
            entry("launcher.show", "Show command bar", .launcher, .active(rebound)),
        ])
        #expect(list.rows == [.init(title: "Top left quarter", keys: "⌃⌥C")])
        #expect(list.unboundCount == 2)
    }

    // MARK: - Switcher grid gate

    @Test func gridIsOfferedOnlyWithScreenRecordingAndTheOptIn() throws {
        let feature = makeFeature()
        feature.start()
        harness.settings.set(.windowsSwitcherStyle, .grid)
        harness.hotkeys.fire("windows.switcher")
        let model = try #require(presenterModel())
        #expect(!model.gridAvailable && model.style == .list)
        _ = presenter.callbacks?.key(.cancel)

        harness.settings.set(.windowsThumbnails, true)
        harness.hotkeys.fire("windows.switcher")
        #expect(presenterModel()?.gridAvailable == false)        // permission still missing
        _ = presenter.callbacks?.key(.cancel)

        harness.permissions.screenRecording = .granted
        harness.hotkeys.fire("windows.switcher")
        #expect(presenterModel()?.gridAvailable == true)
        #expect(presenterModel()?.style == .grid)
        _ = presenter.callbacks?.key(.toggleStyle)
        #expect(harness.settings.get(.windowsSwitcherStyle) == .list)
    }

    func presenterModel() -> SwitcherViewModel? { presenter.lastModel }
}
