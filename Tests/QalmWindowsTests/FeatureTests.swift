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
            beep: { beeps.count += 1 })
    }

    @Test func declaresEveryHotkeyWithV2Defaults() {
        _ = makeFeature()
        let byID = Dictionary(uniqueKeysWithValues: harness.hotkeys.descriptors.map { ($0.id.rawValue, $0) })
        #expect(byID.count == 18)           // 15 placements, restore, switcher, switcher back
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
                       "lastThird", "nextDisplay", "previousDisplay", "restore"]
        for name in unbound {
            let descriptor = byID["windows.\(name)"]
            #expect(descriptor != nil, "windows.\(name) is not declared")
            #expect(descriptor?.defaultCombo == nil, "windows.\(name) must have no default")
        }
        #expect(byID["windows.restore"]?.title == "Restore Window")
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
        #expect(beeps.count == 2)                       // later presses beep instead of prompting again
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

    @Test func publicSurface() {
        let feature = makeFeature()
        #expect(WindowsFeature.id == .windows)
        #expect(feature.commandProviders.count == 1)
        #expect(feature.commandProviders.first?.id == "windows.commands")
        #expect(feature.commandProviders.first?.feature == .windows)
        #expect(feature.menuItems().isEmpty)
        #expect(feature.makeSettingsView() != nil)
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

    @Test func saveLayoutCommandRecordsThenAsksForNameAndSaves() async throws {
        let feature = makeFeature()
        feature.start()
        layoutWindows.add("com.example.editor", rect(0, 37, 735, 849))
        layoutWindows.add("com.example.mail", rect(735, 37, 735, 849))
        prompter.answer = "Desk"
        let provider = try #require(feature.commandProviders.first as? WindowCommandsProvider)
        let item = try #require(provider.items(matching: "save window layout").first { $0.id.hasSuffix(":saveLayout") })
        _ = await item.action(CommandContext(query: CommandQuery(text: "save", sequence: 1), host: FakeCommandBar(),
                                             targetApp: nil))
        #expect(prompter.suggestions == ["Layout 1"])
        let saved = try #require(feature.layoutStore.layout(named: "Desk"))
        #expect(saved.windows.count == 2)
        #expect(saved.windows[0].frame == LayoutFrame(x: 0, y: 0, width: 0.5, height: 1))
        // The new layout is offered as a command right away.
        #expect(provider.items(matching: "Layout: Desk").contains { $0.title == "Layout: Desk" })
        // Cancelling saves nothing.
        prompter.answer = nil
        _ = await item.action(CommandContext(query: CommandQuery(text: "save", sequence: 2), host: FakeCommandBar(),
                                             targetApp: nil))
        #expect(feature.layoutStore.layouts.count == 1)
    }

    @Test func saveLayoutWithNoWindowsBeepsAndDoesNotAsk() async throws {
        let feature = makeFeature()
        feature.start()
        let provider = try #require(feature.commandProviders.first as? WindowCommandsProvider)
        let item = try #require(provider.items(matching: "save window layout").first { $0.id.hasSuffix(":saveLayout") })
        _ = await item.action(CommandContext(query: CommandQuery(text: "save", sequence: 1), host: FakeCommandBar(),
                                             targetApp: nil))
        #expect(beeps.count == 1)
        #expect(prompter.suggestions.isEmpty)
    }
}
