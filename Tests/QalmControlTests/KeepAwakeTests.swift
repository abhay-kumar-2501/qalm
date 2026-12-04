import Foundation
import QalmCore
import Testing
@testable import QalmControl

struct DurationParserTests {
    @Test(arguments: [
        ("90m", 5400.0), ("1h30m", 5400), ("1h 30m", 5400), ("1h", 3600), ("2 hours", 7200),
        ("45s", 45), ("1.5h", 5400), ("30", 1800), ("10min", 600), ("1hr15min", 4500),
    ])
    func durations(_ text: String, _ seconds: Double) {
        #expect(DurationParser.seconds(text) == seconds)
    }

    @Test(arguments: ["", "h", "abc", "1x", "0", "0m", "1h30", "-5m", "m30", "1:30"])
    func notDurations(_ text: String) {
        #expect(DurationParser.seconds(text) == nil)
    }

    @Test func clockTimes() {
        #expect(DurationParser.clockTime("17:00")! == (17, 0))
        #expect(DurationParser.clockTime("9:05")! == (9, 5))
        #expect(DurationParser.clockTime("5pm")! == (17, 0))
        #expect(DurationParser.clockTime("5:30 pm")! == (17, 30))
        #expect(DurationParser.clockTime("12am")! == (0, 0))
        #expect(DurationParser.clockTime("12pm")! == (12, 0))
        #expect(DurationParser.clockTime("noon")! == (12, 0))
        for bad in ["5", "25:00", "17:60", "17:5", "13pm", "abc", ""] {
            #expect(DurationParser.clockTime(bad) == nil, "\(bad)")
        }
    }

    @Test func nextOccurrenceIsTheNextOneAfterNow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/London"))
        let morning = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9)))
        let today = try #require(DurationParser.nextOccurrence(hour: 17, minute: 0, after: morning, calendar: calendar))
        #expect(today.timeIntervalSince(morning) == 8 * 3600)
        let evening = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 18)))
        let tomorrow = try #require(DurationParser.nextOccurrence(hour: 17, minute: 0, after: evening, calendar: calendar))
        #expect(tomorrow.timeIntervalSince(evening) == 23 * 3600)
        // Exactly at the time: the next day, never "now".
        let atFive = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 17)))
        #expect(try #require(DurationParser.nextOccurrence(hour: 17, minute: 0, after: atFive, calendar: calendar)) > atFive)
    }

    @Test func descriptions() {
        #expect(DurationParser.describe(3600) == "1 hour")
        #expect(DurationParser.describe(5400) == "1 hour 30 minutes")
        #expect(DurationParser.describe(7200) == "2 hours")
        #expect(DurationParser.describe(45 * 60) == "45 minutes")
        #expect(DurationParser.describe(30) == "30 seconds")
        #expect(DurationParser.clockText(hour: 9, minute: 5) == "09:05")
    }

    @Test func awakeCommands() {
        #expect(AwakeCommand.parse(arguments: "") == .hold(.indefinite, display: false))
        #expect(AwakeCommand.parse(arguments: "off") == .off)
        #expect(AwakeCommand.parse(arguments: "stop") == .off)
        #expect(AwakeCommand.parse(arguments: "1h") == .hold(.duration(3600), display: false))
        #expect(AwakeCommand.parse(arguments: "for 90m") == .hold(.duration(5400), display: false))
        #expect(AwakeCommand.parse(arguments: "1h 30m") == .hold(.duration(5400), display: false))
        #expect(AwakeCommand.parse(arguments: "until 17:00") == .hold(.until(hour: 17, minute: 0), display: false))
        #expect(AwakeCommand.parse(arguments: "display") == .hold(.indefinite, display: true))
        #expect(AwakeCommand.parse(arguments: "display too") == .hold(.indefinite, display: true))
        #expect(AwakeCommand.parse(arguments: "display 1h") == .hold(.duration(3600), display: true))
        #expect(AwakeCommand.parse(arguments: "until 5pm display") == .hold(.until(hour: 17, minute: 0), display: true))
        #expect(AwakeCommand.parse(arguments: "until") == nil)
        #expect(AwakeCommand.parse(arguments: "banana") == nil)
    }

    @Test func spanTitles() {
        #expect(AwakeSpan.duration(3600).title(display: false) == "Keep awake for 1 hour")
        #expect(AwakeSpan.until(hour: 17, minute: 0).title(display: false) == "Keep awake until 17:00")
        #expect(AwakeSpan.indefinite.title(display: false) == "Keep awake until turned off")
        #expect(AwakeSpan.duration(600).title(display: true) == "Keep awake, display too, for 10 minutes")
    }
}

@MainActor struct KeepAwakeControllerTests {
    @MainActor struct Rig {
        let clock = ManualClock()
        let assertions = FakeAssertions()
        let battery = FakeBattery()
        let activities = RecordingActivities()
        let controller: KeepAwakeController
        var floor = 15
        init(floor: Int = 15) {
            let clock = clock
            self.floor = floor
            controller = KeepAwakeController(assertions: assertions, battery: battery, activities: activities,
                                             scheduler: clock, now: { clock.now }, batteryFloor: { floor })
        }
    }

    @Test func holdsUntilSwitchedOff() {
        let rig = Rig()
        #expect(rig.controller.start(display: false, until: nil) == .started)
        #expect(rig.assertions.held == false)
        #expect(rig.controller.state == .on(display: false, until: nil))
        #expect(rig.clock.pendingCount == 0)     // no timer for an indefinite hold
        let activity = rig.activities.current.first
        #expect(activity?.id == "control.keepAwake")
        #expect(activity?.kind == .keepAwake)
        #expect(activity?.lifetime == .ongoing)
        #expect(activity?.readout == .text("Awake"))   // sentence case, not capitals (round 2 H)

        rig.clock.advance(by: 86_400)
        #expect(rig.controller.isOn)
        rig.controller.release(.user)
        #expect(!rig.assertions.isHeld)
        #expect(rig.controller.lastRelease == .user)
        #expect(!rig.activities.isLive("control.keepAwake"))
        #expect(rig.battery.observerCount == 0)
    }

    @Test func displayVariantTakesTheDisplayAssertion() {
        let rig = Rig()
        rig.controller.start(display: true, until: nil)
        #expect(rig.assertions.held == true)
    }

    @Test func expiresWithOneOneShotTimer() {
        let rig = Rig()
        let end = rig.clock.now.addingTimeInterval(3600)
        rig.controller.start(display: false, until: end)
        #expect(rig.clock.scheduledDelays == [3600])
        #expect(rig.activities.current.first?.readout == .countdown(until: end))
        rig.clock.advance(by: 3599)
        #expect(rig.controller.isOn)
        rig.clock.advance(by: 1)
        #expect(!rig.controller.isOn)
        #expect(rig.controller.lastRelease == .expired)
        #expect(!rig.assertions.isHeld)
        #expect(rig.activities.ended.contains("control.keepAwake"))
        #expect(rig.clock.pendingCount == 0)
    }

    @Test func aTimerFiringEarlyWaitsForTheRest() {
        let rig = Rig()
        rig.controller.start(display: false, until: rig.clock.now.addingTimeInterval(600))
        // The timer fires a minute early: the controller waits for the rest.
        rig.clock.advance(by: 540, firing: false)
        rig.clock.fireAll()
        #expect(rig.controller.isOn)
        rig.clock.advance(by: 60)
        #expect(!rig.controller.isOn)
    }

    @Test func reevaluateAfterWakeReleasesAPassedEnd() {
        let rig = Rig()
        rig.controller.start(display: false, until: rig.clock.now.addingTimeInterval(600))
        rig.clock.advance(by: 3600, firing: false)      // asleep with the lid closed
        rig.controller.reevaluate()
        #expect(!rig.controller.isOn)
        #expect(rig.controller.lastRelease == .expired)
    }

    @Test func togglingReleases() {
        let rig = Rig()
        #expect(rig.controller.toggle(display: false) == .started)
        #expect(rig.controller.toggle(display: false) == nil)
        #expect(!rig.controller.isOn)
        #expect(rig.assertions.releaseCount == 1)
    }

    @Test func restartingReplacesTheTimer() {
        let rig = Rig()
        rig.controller.start(display: false, until: rig.clock.now.addingTimeInterval(60))
        rig.controller.start(display: true, until: nil)
        rig.clock.advance(by: 120)
        #expect(rig.controller.state == .on(display: true, until: nil))
        #expect(rig.battery.observerCount == 1)
    }

    @Test func batteryFloorReleasesOnBatteryOnly() {
        let rig = Rig()
        rig.controller.start(display: false, until: nil)
        rig.battery.set(onBattery: false, percent: 10)       // charging at 10%: keep holding
        #expect(rig.controller.isOn)
        rig.battery.set(onBattery: true, percent: 16)
        #expect(rig.controller.isOn)
        rig.battery.set(onBattery: true, percent: 15)
        #expect(!rig.controller.isOn)
        #expect(rig.controller.lastRelease == .battery)
        #expect(!rig.assertions.isHeld)
        #expect(rig.battery.observerCount == 0)
    }

    @Test func refusesToStartBelowTheFloor() {
        let rig = Rig(floor: 20)
        rig.battery.isOnBattery = true
        rig.battery.percent = 20
        #expect(rig.controller.start(display: false, until: nil) == .batteryLow(percent: 20))
        #expect(rig.assertions.acquireCount == 0)
        rig.battery.percent = 21
        #expect(rig.controller.start(display: false, until: nil) == .started)
    }

    @Test func refusesAPassedEndAndAFailedAssertion() {
        let rig = Rig()
        #expect(rig.controller.start(display: false, until: rig.clock.now) == .alreadyPast)
        rig.assertions.refuse = true
        #expect(rig.controller.start(display: false, until: nil) == .failed)
        #expect(!rig.controller.isOn)
        #expect(rig.activities.posted.isEmpty)
    }

    @Test func activityStopActionReleases() {
        let rig = Rig()
        rig.controller.start(display: false, until: nil)
        rig.activities.current.first?.actions.first?.run()
        #expect(!rig.controller.isOn)
    }
}

@MainActor struct KeepAwakeProviderTests {
    @Test func argumentRows() async throws {
        let h = ControlHarness()
        let provider = h.provider("control.awake")
        let hour = try #require(await rows(provider, "awake 1h").first)
        #expect(hour.title == "Keep awake for 1 hour")
        #expect(hour.score == ControlRanking.argumentScore)
        #expect(try #require(await rows(provider, "awake until 17:00").first).title == "Keep awake until 17:00")
        #expect(try #require(await rows(provider, "awake display 30m").first).title == "Keep awake, display too, for 30 minutes")
        #expect(try #require(await rows(provider, "awake").first).title == "Keep awake until turned off")
        #expect(try #require(await rows(provider, "awake off").first).title == "Stop keeping awake")
        #expect(await rows(provider, "awake banana").isEmpty)
        #expect(await rows(provider, "").isEmpty)

        let outcome = await hour.action(h.commandContext("awake 1h"))
        #expect(isDismiss(outcome))
        #expect(h.feature.keepAwake.state == .on(display: false, until: h.clock.now.addingTimeInterval(3600)))
    }

    @Test func fuzzyRowAndToggle() async throws {
        let h = ControlHarness()
        let provider = h.provider("control.awake")
        let row = try #require(await rows(provider, "caffein").first)
        #expect(row.title == "Keep awake until turned off")
        #expect(row.score >= 0.5 && row.score <= 0.9)
        _ = await row.action(h.commandContext())
        #expect(h.feature.keepAwake.isOn)
        // Plain `awake` while held is the toggle.
        let toggle = try #require(await rows(provider, "awake").first)
        #expect(toggle.title == "Stop keeping awake")
        _ = await toggle.action(h.commandContext())
        #expect(!h.feature.keepAwake.isOn)
    }

    @Test func displayDefaultFromSettings() async throws {
        let h = ControlHarness()
        h.settings.set(.controlKeepAwakeDisplay, true)
        let row = try #require(await rows(h.provider("control.awake"), "awake 1h").first)
        #expect(row.title == "Keep awake, display too, for 1 hour")
    }

    @Test func displaySettingAppliesToARunningKeepAwake() {
        let h = ControlHarness()
        h.feature.start()
        h.feature.keepAwake.start(display: false, until: nil)
        #expect(h.assertions.held == false)
        h.settings.set(.controlKeepAwakeDisplay, true)
        #expect(h.assertions.held == true)
        #expect(h.feature.keepAwake.state == .on(display: true, until: nil))
        h.settings.set(.controlKeepAwakeDisplay, false)
        #expect(h.assertions.held == false)
    }

    @Test func togglingDisplayInTheLastSecondSaysNothing() {
        let h = ControlHarness()
        h.feature.start()
        h.feature.keepAwake.start(display: false, until: h.clock.now.addingTimeInterval(1))
        h.clock.now = h.clock.now.addingTimeInterval(2)          // passed, expiry not yet delivered
        h.settings.set(.controlKeepAwakeDisplay, true)
        #expect(h.notices.shown.isEmpty)
    }

    @Test func batteryLowStartIsReportedAsANotice() async throws {
        let h = ControlHarness()
        h.battery.isOnBattery = true
        h.battery.percent = 10
        let row = try #require(await rows(h.provider("control.awake"), "awake 1h").first)
        _ = await row.action(h.commandContext())
        #expect(!h.feature.keepAwake.isOn)
        #expect(h.notices.shown.last?.id == "control.keepAwake.failed")
    }
}
