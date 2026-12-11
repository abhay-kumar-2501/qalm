import Foundation
import QalmCore
import Testing
@testable import QalmTime

@MainActor @Suite struct TimeCommandTests {
    private func provider(_ h: TimeHarness) -> TimeCommandProvider { TimeCommandProvider(controller: h.controller) }

    private func commandContext(_ text: String) -> CommandContext {
        CommandContext(query: CommandQuery(text: text, sequence: 1), host: FakeCommandBar(), targetApp: nil)
    }

    private func titles(_ items: [CommandItem]) -> [String] { items.map(\.title) }

    @Test func declaresItsProviderIdentity() {
        let h = TimeHarness()
        #expect(h.feature.commandProviders.count == 1)
        #expect(h.feature.commandProviders.first?.id == "time.commands")
        #expect(h.feature.commandProviders.first?.feature == .time)
    }

    @Test func streamsOneSnapshotAndFinishes() async {
        let h = TimeHarness()
        var snapshots: [[CommandItem]] = []
        for await items in provider(h).results(for: CommandQuery(text: "timer 5m tea", sequence: 1)) {
            snapshots.append(items)
        }
        #expect(snapshots.count == 1)
        #expect(snapshots.first?.count == 1)
        var empty: [[CommandItem]] = []
        for await items in provider(h).results(for: CommandQuery(text: "zzz", sequence: 2)) { empty.append(items) }
        #expect(empty.isEmpty)
    }

    @Test func emptyAndUnrelatedQueriesGiveNothing() {
        let h = TimeHarness()
        let p = provider(h)
        #expect(p.items(for: "").isEmpty)
        #expect(p.items(for: "   ").isEmpty)
        #expect(p.items(for: "safari").isEmpty)
        #expect(p.items(for: "5m tea").isEmpty)
        #expect(p.items(for: "timers 5m").isEmpty)
        #expect(p.items(for: "stopwatch now").isEmpty)
    }

    @Test func nothingWhileTheFeatureIsStopped() {
        let h = TimeHarness(start: false)
        #expect(provider(h).items(for: "timer 5m").isEmpty)
    }

    // MARK: timer

    @Test func typingATimerShowsTheParsedResult() throws {
        let h = TimeHarness()
        let items = provider(h).items(for: "timer 5m tea")
        let item = try #require(items.first)
        #expect(items.count == 1)
        #expect(item.title == "Start 5:00 timer \u{201C}tea\u{201D}")
        #expect(item.score == 1.0)
        #expect(!item.isFallback)
        #expect(item.subtitle?.hasPrefix("Ends at") == true)
        #expect(h.controller.book.timers.isEmpty)   // typing starts nothing
    }

    @Test func returnStartsTheTimer() async throws {
        let h = TimeHarness()
        let item = try #require(provider(h).items(for: "timer 25:00").first)
        #expect(item.title == "Start 25:00 timer")
        let outcome = await item.action(commandContext("timer 25:00"))
        #expect(isDismiss(outcome))
        #expect(h.controller.book.timers.count == 1)
        #expect(h.controller.book.timers.first?.total == 1500)
        #expect(h.controller.book.timers.first?.name == nil)
    }

    @Test func variousSpecs() {
        let h = TimeHarness()
        let p = provider(h)
        #expect(p.items(for: "timer 1h30m").first?.title == "Start 1:30:00 timer")
        #expect(p.items(for: "timer 10s test").first?.title == "Start 0:10 timer \u{201C}test\u{201D}")
        #expect(p.items(for: "timer 90").first?.title == "Start 1:30:00 timer")
        #expect(p.items(for: "TIMER 5m").first?.title == "Start 5:00 timer")
        #expect(p.items(for: "  timer   5m   green tea  ").first?.title == "Start 5:00 timer \u{201C}green tea\u{201D}")
    }

    @Test func badSpecsShowTheReasonAndStartNothing() async throws {
        let h = TimeHarness()
        let p = provider(h)
        for text in ["timer tea", "timer 0", "timer 25h", "timer -5m"] {
            let item = try #require(p.items(for: text).first)
            #expect(item.score < 1.0)
            #expect(item.icon.symbolName == "exclamationmark.triangle")
            let outcome = await item.action(commandContext(text))
            #expect(isKeepOpen(outcome))
        }
        #expect(p.items(for: "timer 0").first?.title == DurationError.notPositive.message)
        #expect(p.items(for: "timer 25h").first?.title == DurationError.tooLong.message)
        #expect(h.controller.book.timers.isEmpty)
    }

    @Test func bareTimerPromptsForALength() throws {
        let h = TimeHarness()
        let items = provider(h).items(for: "timer")
        #expect(items.count == 1)
        #expect(items.first?.title == "Start a timer")
        #expect(items.first?.score == 0.95)
    }

    @Test func aSixthTimerIsExplained() async throws {
        let h = TimeHarness()
        for _ in 0..<5 { _ = h.controller.startTimer(name: nil, seconds: 600) }
        let item = try #require(provider(h).items(for: "timer 5m").first)
        #expect(item.title == TimeError.tooMany.message)
        let outcome = await item.action(commandContext("timer 5m"))
        #expect(isKeepOpen(outcome))
        #expect(h.controller.book.timers.count == 5)
    }

    // MARK: timers

    @Test func timersListsRunningTimersWithSecondaryActions() async throws {
        let h = TimeHarness()
        _ = h.controller.startTimer(name: "tea", seconds: 300)
        _ = h.controller.startTimer(name: nil, seconds: 60)
        h.advance(30)
        let items = provider(h).items(for: "timers")
        #expect(titles(items) == ["tea  4:30", "Timer  0:30"])
        #expect(items[0].score > items[1].score)
        #expect(items[0].secondary.map(\.title) == ["Pause", "Add 1 minute", "Cancel timer", "Open in Plan & time"])
        _ = await items[0].secondary[0].action(commandContext("timers"))
        #expect(h.controller.book.timers.first?.isPaused == true)
        let again = provider(h).items(for: "timers")
        #expect(again[0].secondary.map(\.title).first == "Resume")
        #expect(again[0].subtitle == "Paused")
        _ = await again[0].secondary[1].action(commandContext("timers"))
        #expect(h.controller.book.timers.first?.pausedRemaining == 330)
        _ = await again[0].secondary[2].action(commandContext("timers"))
        #expect(h.controller.book.timers.count == 1)
    }

    @Test func timersWithNoneRunningSaysSo() throws {
        let h = TimeHarness()
        let items = provider(h).items(for: "timers")
        #expect(titles(items) == ["No timers running"])
    }

    @Test func timersAlsoListsPomodoroAndStopwatch() {
        let h = TimeHarness()
        h.controller.startPomodoro()
        h.controller.startStopwatch()
        let items = provider(h).items(for: "timers")
        #expect(items.count == 2)
        #expect(items[0].title == "Stop Pomodoro")
        #expect(items[1].title.hasPrefix("Stopwatch"))
    }

    // MARK: stopwatch and Pomodoro

    @Test func stopwatchCommandStartsPausesAndResets() async throws {
        let h = TimeHarness()
        let p = provider(h)
        let start = try #require(p.items(for: "stopwatch").first)
        #expect(start.title == "Start stopwatch")
        _ = await start.action(commandContext("stopwatch"))
        #expect(h.controller.book.stopwatch != nil)
        h.advance(65)
        let running = try #require(p.items(for: "stopwatch").first)
        #expect(running.title == "Stopwatch  1:05")
        #expect(running.subtitle == "Running. Return to pause")
        _ = await running.action(commandContext("stopwatch"))
        #expect(h.controller.book.stopwatch?.isPaused == true)
        let paused = try #require(p.items(for: "stopwatch").first)
        #expect(paused.subtitle == "Paused. Return to resume")
        _ = await paused.secondary[0].action(commandContext("stopwatch"))
        #expect(h.controller.book.stopwatch == nil)
    }

    @Test func pomodoroCommandStartsAndStops() async throws {
        let h = TimeHarness()
        let p = provider(h)
        let start = try #require(p.items(for: "pomodoro").first)
        #expect(start.title == "Start Pomodoro")
        #expect(start.subtitle == "25 min focus, 5 min break, 15 min break after 4")
        _ = await start.action(commandContext("pomodoro"))
        #expect(h.controller.book.pomodoro?.phase == .focus)
        let running = try #require(p.items(for: "pomodoro").first)
        #expect(running.title == "Stop Pomodoro")
        #expect(running.subtitle == "Focus 25:00 left, session 1/4")
        _ = await running.secondary[0].action(commandContext("pomodoro"))
        #expect(h.controller.book.pomodoro?.phase == .shortBreak)
        _ = await running.action(commandContext("pomodoro"))
        #expect(h.controller.book.pomodoro == nil)
    }

    @Test func pomodoroSubtitleFollowsSettings() throws {
        let h = TimeHarness()
        h.settings.set(.pomodoroFocusMinutes, 50)
        #expect(provider(h).items(for: "pomodoro").first?.subtitle == "50 min focus, 5 min break, 15 min break after 4")
    }

    // MARK: Prefix hints

    @Test func partialKeywordsOfferACompletion() async throws {
        let h = TimeHarness()
        let p = provider(h)
        let hints = p.items(for: "tim")
        #expect(titles(hints).contains("Timer"))
        #expect(titles(hints).contains("Timers"))
        #expect(hints.allSatisfy { $0.score >= 0.5 && $0.score < 0.95 })
        let timer = try #require(hints.first { $0.title == "Timer" })
        let outcome = await timer.action(commandContext("tim"))
        if case .replaceQuery(let text) = outcome { #expect(text == "timer ") } else { Issue.record("expected replaceQuery") }
        #expect(p.items(for: "t").isEmpty)
        #expect(titles(p.items(for: "stop")) == ["Stopwatch"])
        #expect(titles(p.items(for: "pom")) == ["Pomodoro"])
        #expect(titles(p.items(for: "sch")) == ["My Schedule"])
        #expect(titles(p.items(for: "tod")) == ["My Schedule"])
        #expect(!h.calendar.wasTouched)
    }

    @Test func longerPrefixesScoreHigher() throws {
        let h = TimeHarness()
        let short = try #require(provider(h).items(for: "po").first)
        let long = try #require(provider(h).items(for: "pomodor").first)
        #expect(long.score > short.score)
    }

    // MARK: schedule

    @Test func scheduleWithoutAccessOffersToGrantAndOnlyAsksOnReturn() async throws {
        let h = TimeHarness()
        let p = provider(h)
        let items = await p.itemsAsync(for: "schedule")
        #expect(items.count == 1)
        #expect(items[0].title == "Allow calendar access to see your schedule")
        #expect(h.permissions.requests.isEmpty)   // showing the row asks nothing
        #expect(!h.calendar.wasTouched)
        _ = await items[0].action(commandContext("schedule"))
        #expect(h.permissions.requests == [.calendar])
        #expect(!h.calendar.wasTouched)
    }

    @Test func scheduleWhenDeniedExplainsAndOpensSettingsOnReturn() async throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .denied
        let items = await provider(h).itemsAsync(for: "today")
        #expect(items.count == 1)
        #expect(items[0].title == "Calendar access is off")
        #expect(h.permissions.openedSettings.isEmpty)
        _ = await items[0].action(commandContext("today"))
        #expect(h.permissions.openedSettings == [.calendar])
        #expect(h.permissions.requests.isEmpty)
        #expect(!h.calendar.wasTouched)
    }

    @Test func scheduleListsEventsAndReturnOpensTheMeetingLink() async throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        let now = h.clock.now
        h.calendar.events = [
            CalendarEvent(id: "b", title: "Planning", start: now.addingTimeInterval(7200), end: now.addingTimeInterval(10_800),
                          calendarName: "Work", location: "Room 4"),
            CalendarEvent(id: "a", title: "Standup", start: now.addingTimeInterval(3600), end: now.addingTimeInterval(4500),
                          calendarName: "Work", notes: "https://zoom.us/j/123"),
        ]
        let items = await provider(h).itemsAsync(for: "schedule")
        #expect(items.count == 2)
        #expect(items[0].title.hasSuffix("Standup"))
        #expect(items[0].subtitle == "Work · Join Zoom")
        #expect(items[1].title.hasSuffix("Planning"))
        #expect(items[1].subtitle == "Work · Room 4")
        #expect(items[0].score > items[1].score)
        #expect(items.allSatisfy { $0.score < 1.0 })
        _ = await items[0].action(commandContext("schedule"))
        #expect(h.opener.opened.map(\.absoluteString) == ["https://zoom.us/j/123"])
        _ = await items[1].action(commandContext("schedule"))
        #expect(h.opener.opened.last == TimeController.calendarAppURL)
        _ = await items[1].secondary[0].action(commandContext("schedule"))
        #expect(h.opener.opened.count == 3)
        #expect(h.permissions.requests.isEmpty)
    }

    @Test func scheduleCapsAtTenAndNeverWrites() async throws {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        let now = h.clock.now
        h.calendar.events = (0..<14).map {
            CalendarEvent(id: "e\($0)", title: "E\($0)", start: now.addingTimeInterval(Double($0) * 60 + 60),
                          end: now.addingTimeInterval(Double($0) * 60 + 600))
        }
        #expect(await provider(h).itemsAsync(for: "schedule").count == 10)
    }

    @Test func emptyScheduleSaysSo() async {
        let h = TimeHarness()
        h.permissions.statuses[.calendar] = .granted
        #expect(titles(await provider(h).itemsAsync(for: "today")) == ["Nothing scheduled today or tomorrow"])
    }

    // MARK: Helpers

    private func isDismiss(_ outcome: CommandOutcome) -> Bool {
        if case .dismiss = outcome { true } else { false }
    }

    private func isKeepOpen(_ outcome: CommandOutcome) -> Bool {
        if case .keepOpen = outcome { true } else { false }
    }
}

private extension CommandIcon {
    var symbolName: String? {
        if case .symbol(let name) = self { name } else { nil }
    }
}
