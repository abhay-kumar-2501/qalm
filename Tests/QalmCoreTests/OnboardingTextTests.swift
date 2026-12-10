import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct OnboardingTextTests {
    @MainActor private final class StubHotkeys: HotkeyRegistering {
        var states: [HotkeyID: HotkeyState] = [:]
        func declare(_ descriptor: HotkeyDescriptor, handler: @escaping @MainActor () -> Void) {}
        func state(of id: HotkeyID) -> HotkeyState { states[id] ?? .unbound }
        var all: [(descriptor: HotkeyDescriptor, state: HotkeyState)] { [] }
        func validate(_ combo: KeyCombo, for id: HotkeyID) -> HotkeyConflict? { nil }
        func rebind(_ id: HotkeyID, to combo: KeyCombo?) -> HotkeyState { .unbound }
        func resetToDefault(_ id: HotkeyID) -> HotkeyState { .unbound }
        func observeStates(_ onChange: @escaping @MainActor (HotkeyID, HotkeyState) -> Void) -> ObservationToken { ObservationToken {} }
    }

    @Test func theWelcomeLineDoesNotCountFeatures() {
        #expect(!OnboardingText.welcomeIntro.contains("four"))
        #expect(OnboardingText.welcomeIntro.contains("all switchable"))
    }

    @Test func theStepCounterCountsOnlyTheShownSteps() {
        let all = OnboardingStep.allCases
        // Accessibility not granted: every step is shown.
        #expect(OnboardingStep.screenRecording.position(accessibilityGranted: false) == (3, all.count))
        // Granted: the page after Welcome is "Step 2", not "Step 3", out of one fewer.
        let next = OnboardingStep.welcome.moved(by: 1, accessibilityGranted: true)
        #expect(next == .screenRecording)
        #expect(OnboardingStep.welcome.position(accessibilityGranted: true) == (1, all.count - 1))
        #expect(next.position(accessibilityGranted: true) == (2, all.count - 1))
        #expect(OnboardingStep.launchAtLogin.position(accessibilityGranted: true) == (all.count - 1, all.count - 1))
        // Opened on the Accessibility step itself: it is shown, so it is counted.
        #expect(OnboardingStep.accessibility.position(accessibilityGranted: true) == (2, all.count))
    }

    @Test func shortcutsComeFromTheRegistryNotFromText() {
        let registry = StubHotkeys()
        registry.states["telemetry.dashboard"] = .active(KeyCombo(keyCode: KeyCode.d, modifiers: [.command, .shift]))
        registry.states["scale.toggle"] = .conflict(KeyCombo(keyCode: KeyCode.s, modifiers: [.control, .option]), .registrationFailed(osStatus: -1))
        let dashboard = OnboardingText.shortcut("telemetry.dashboard", in: registry)
        #expect(dashboard == KeyCombo(keyCode: KeyCode.d, modifiers: [.command, .shift]).displayString)
        #expect(OnboardingText.shortcut("scale.toggle", in: registry) == nil)       // a clash is not a shortcut
        #expect(OnboardingText.shortcut("claude.invoke", in: registry) == nil)
        let text = OnboardingText.instrumentsIntro(dashboardShortcut: dashboard, scaleShortcut: nil)
        #expect(text.contains("Mac Stats dashboard (\(dashboard ?? ""))"))
        #expect(!text.contains("⌃⌥D") && !text.contains("⌃⌥S") && text.contains("trackpad scale."))
    }
}
