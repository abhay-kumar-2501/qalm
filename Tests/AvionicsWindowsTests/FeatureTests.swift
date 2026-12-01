import CoreGraphics
import AvionicsCore
import Testing
@testable import AvionicsWindows

@MainActor @Suite struct WindowsFeatureTests {
    let harness = FeatureHarness()
    let window = FakeWindow(rect(100, 100, 800, 600))
    let presenter = FakePresenter()
    let switchable = [FakeSwitchable("a"), FakeSwitchable("b")]
    var beeps = BeepCounter()

    @MainActor final class BeepCounter {
        var count = 0
    }

    func makeFeature() -> WindowsFeature {
        let all = rows(["a", "b"])
        let beeps = self.beeps
        return WindowsFeature(
            context: harness.context, windows: FakeWindowProvider(window), screens: FakeScreens(Layouts.single),
            enumerator: FakeEnumerator([(all[0], switchable[0]), (all[1], switchable[1])]),
            presenter: presenter, modifiers: FakeModifiers(held: true), beep: { beeps.count += 1 })
    }

    @Test func declaresEveryHotkeyWithSpecDefaults() {
        _ = makeFeature()
        let byID = Dictionary(uniqueKeysWithValues: harness.hotkeys.descriptors.map { ($0.id.rawValue, $0) })
        #expect(byID.count == 17)
        #expect(harness.hotkeys.descriptors.allSatisfy { $0.feature == .windows })
        let expected: [String: String] = [
            "windows.switcher": "⌃⌥Tab", "windows.switcherBack": "⌃⌥⇧Tab",
            "windows.leftHalf": "⌃⌥←", "windows.rightHalf": "⌃⌥→",
            "windows.topHalf": "⌃⌥↑", "windows.bottomHalf": "⌃⌥↓",
            "windows.topLeft": "⌃⌥U", "windows.topRight": "⌃⌥I",
            "windows.bottomLeft": "⌃⌥J", "windows.bottomRight": "⌃⌥K",
            "windows.firstThird": "⌃⌥D", "windows.centerThird": "⌃⌥F", "windows.lastThird": "⌃⌥G",
            "windows.maximize": "⌃⌥Return", "windows.center": "⌃⌥C",
            "windows.nextDisplay": "⌃⌥⌘→", "windows.previousDisplay": "⌃⌥⌘←",
        ]
        for (id, display) in expected {
            let combo = KeyCombo(string: display)
            #expect(combo != nil, "unparsable \(display)")
            #expect(byID[id]?.defaultCombo == combo, "\(id)")
        }
        // Spec key codes.
        #expect(byID["windows.switcher"]?.defaultCombo?.keyCode == 48)
        #expect(byID["windows.maximize"]?.defaultCombo?.keyCode == 36)
        #expect(byID["windows.lastThird"]?.defaultCombo?.keyCode == 5)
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

    @Test func publicSurfaceIsEmptyButValid() {
        let feature = makeFeature()
        #expect(WindowsFeature.id == .windows)
        #expect(feature.commandProviders.isEmpty)
        #expect(feature.menuItems().isEmpty)
        #expect(feature.makeSettingsView() == nil)
    }
}
