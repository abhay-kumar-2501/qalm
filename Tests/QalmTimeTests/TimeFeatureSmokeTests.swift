import QalmCore
import Testing
@testable import QalmTime

@MainActor @Suite struct TimeFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(TimeFeature.id == .time)
    }

    @Test func constructionStartsNothing() {
        let h = TimeHarness(start: false)
        #expect(h.power.observerCount == 0)
        #expect(h.settings.observerCount("time.calendarActivity") == 0)
        #expect(h.context.verbs.verbs(of: .time).isEmpty)
        #expect(h.scheduler.entries.isEmpty)
        #expect(h.center.current.isEmpty)
        #expect(!h.calendar.wasTouched)
    }

    @Test func startAndStopThroughTheFeature() {
        let h = TimeHarness(start: false)
        h.feature.start()
        #expect(h.context.verbs.verbs(of: .time).count == 5)
        #expect(h.power.observerCount == 1)
        h.feature.stop()
        #expect(h.context.verbs.verbs(of: .time).isEmpty)
        #expect(h.power.observerCount == 0)
    }

    @Test func theCheatSheetWordForPlanAndTimeFindsIt() throws {
        let h = TimeHarness()
        let id = try #require(h.hotkeys.declared.first?.id)
        let word = try #require(CheatSheet.commandBarWord(for: id))
        let provider = try #require(h.feature.commandProviders.first as? TimeCommandProvider)
        #expect(!provider.items(for: word).isEmpty)
    }

    @Test func menuItemsOpenThePanelThenListRunningTimers() {
        let h = TimeHarness()
        #expect(h.feature.menuItems().map(\.title) == ["Plan & Time"])
        _ = h.controller.startTimer(name: "tea", seconds: 300)
        h.controller.startStopwatch()
        let items = h.feature.menuItems()
        #expect(items.map(\.title) == ["Plan & Time", "tea  5:00", "Stopwatch  0:00"])
        #expect(items.first?.isEnabled == true)
        #expect(items.first?.target != nil)
        #expect(items.dropFirst().allSatisfy { !$0.isEnabled })
    }

    @Test func providesASettingsView() {
        let h = TimeHarness()
        #expect(h.feature.makeSettingsView() != nil)
    }

    @Test func calendarCopyExplainsEachState() {
        #expect(CalendarSettingsCopy.explanation(status: .denied, enabled: true).contains("System Settings"))
        #expect(CalendarSettingsCopy.explanation(status: .denied, enabled: false).contains("cannot read events"))
        #expect(CalendarSettingsCopy.explanation(status: .notDetermined, enabled: false).contains("never reads your calendar"))
        #expect(CalendarSettingsCopy.explanation(status: .granted, enabled: true).contains("only reads"))
        #expect(CalendarSettingsCopy.explanation(status: .granted, enabled: false).contains("Switch the activity on"))
        #expect(CalendarSettingsCopy.showsSettingsButton(status: .denied))
        #expect(!CalendarSettingsCopy.showsSettingsButton(status: .granted))
        #expect(!CalendarSettingsCopy.showsSettingsButton(status: .notDetermined))
    }

    @Test func settingKeysUseTheDocumentedNamesAndDefaults() {
        #expect(SettingKey<TimerBook>.timeTimers.name == "time.timers")
        #expect(SettingKey<String>.timeSound.name == "time.sound")
        #expect(SettingKey<String>.timeSound.defaultValue == "Glass")
        #expect(SettingKey<Int>.pomodoroFocusMinutes.name == "time.pomodoro.focusMinutes")
        #expect(SettingKey<Int>.pomodoroFocusMinutes.defaultValue == 25)
        #expect(SettingKey<Int>.pomodoroShortBreakMinutes.name == "time.pomodoro.shortBreakMinutes")
        #expect(SettingKey<Int>.pomodoroShortBreakMinutes.defaultValue == 5)
        #expect(SettingKey<Int>.pomodoroLongBreakMinutes.name == "time.pomodoro.longBreakMinutes")
        #expect(SettingKey<Int>.pomodoroLongBreakMinutes.defaultValue == 15)
        #expect(SettingKey<Int>.pomodoroLongBreakEvery.name == "time.pomodoro.longBreakEvery")
        #expect(SettingKey<Int>.pomodoroLongBreakEvery.defaultValue == 4)
        #expect(SettingKey<Bool>.timeCalendarActivity.name == "time.calendarActivity")
        #expect(SettingKey<Bool>.timeCalendarActivity.defaultValue == false)
    }
}

@MainActor @Suite struct TimeVerbSignatureTests {
    @Test func registeredVerbsMatchTheSharedSignatureTable() throws {
        let h = TimeHarness()
        let verbs = h.context.verbs.verbs(of: .time)
        #expect(verbs.count == 5)
        try VerbSignatureSync.check(verbs, prefix: "time.")
    }
}
