import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// An activity as a feature would post it.
func islandActivity(_ id: String, _ kind: ActivityKind, _ lifetime: ActivityLifetime,
                    urgency: ActivityUrgency = .normal, readout: ActivityReadout = .none) -> Activity {
    Activity(id: id, kind: kind, lifetime: lifetime, urgency: urgency,
             glyph: ActivityGlyph(symbol: "circle"), readout: readout, title: id)
}

let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

/// Spec 6.4 rules and 6.6 item 8.
@Suite struct IslandArbiterTests {
    let volume = islandActivity("audio.volume", .audio, .transient(seconds: 1.6), readout: .level(0.4))
    let snap = islandActivity("windows.snapped", .windowSnap, .transient(seconds: 0.9))
    let clipboard = islandActivity("clipboard.captured", .clipboard, .transient(seconds: 1.2))
    let plug = islandActivity("power.plug", .power, .transient(seconds: 4))
    let timerFinished = islandActivity("timer.finished.tea", .timer, .transient(seconds: 60), urgency: .urgent)
    let timerRunning = islandActivity("timer.running.tea", .timer, .ongoing)
    let charging = islandActivity("power.charging", .power, .ongoing)
    let mic = islandActivity("privacy.mic", .privacy, .ongoing)
    let camera = islandActivity("privacy.camera", .privacy, .ongoing)
    let calendar = islandActivity("calendar.next", .calendar, .ongoing)

    // MARK: 6.6 item 8

    @Test func snapDuringVolumeChangeQueuesAndShowsAfterIt() {
        var arbiter = IslandArbiter()
        arbiter.post(volume, now: at(0))
        arbiter.post(snap, now: at(0.3))
        #expect(arbiter.presentation().primary?.id == "audio.volume")
        #expect(arbiter.presentation().queued.map(\.id) == ["windows.snapped"])
        // The bus expires the snap 0.9 s after its post; the arbiter keeps its own clock.
        arbiter.expire(id: "windows.snapped", now: at(1.2))
        #expect(arbiter.presentation().queued.map(\.id) == ["windows.snapped"])
        #expect(arbiter.nextDeadline == at(1.6))
        arbiter.advance(now: at(1.6))
        #expect(arbiter.presentation().primary?.id == "windows.snapped")
        #expect(arbiter.nextDeadline == at(2.5))
        arbiter.advance(now: at(2.5))
        #expect(arbiter.presentation().isIdle)
        #expect(arbiter.nextDeadline == nil)
    }

    @Test func fiveClipboardCapturesInOneSecondShowOneActivityWithCountFive() {
        var arbiter = IslandArbiter()
        for i in 0..<5 { arbiter.post(clipboard, now: at(Double(i) * 0.2)) }
        let presentation = arbiter.presentation()
        #expect(presentation.primary?.id == "clipboard.captured")
        #expect(presentation.primary?.count == 5)
        #expect(presentation.queued.isEmpty)
        // Counter-only updates do not restart the clock: it ends 1.2 s after the first.
        #expect(arbiter.nextDeadline == at(1.2))
    }

    @Test func rateLimitWindowReopensAfterTwoSeconds() {
        var arbiter = IslandArbiter()
        arbiter.post(snap, now: at(0))
        arbiter.post(snap, now: at(1.5))      // inside the window, after expiry: dropped
        arbiter.advance(now: at(1.5))
        #expect(arbiter.presentation().isIdle)
        arbiter.post(snap, now: at(2.1))
        #expect(arbiter.presentation().primary?.id == "windows.snapped")
        #expect(arbiter.presentation().primary?.count == 1)
    }

    @Test func timerFinishingDuringVolumeChangeReplacesItAtOnce() {
        var arbiter = IslandArbiter()
        arbiter.post(volume, now: at(0))
        arbiter.post(timerFinished, now: at(0.1))   // well inside the 0.8 s dwell
        #expect(arbiter.presentation().primary?.id == "timer.finished.tea")
        #expect(arbiter.presentation().primaryClass == .urgent)
    }

    @Test func queueOfFourDropsTheLowestRanked() {
        var arbiter = IslandArbiter()
        arbiter.post(volume, now: at(0))
        arbiter.post(islandActivity("bluetooth.connected", .bluetooth, .transient(seconds: 4)), now: at(0.1))
        arbiter.post(clipboard, now: at(0.2))
        arbiter.post(snap, now: at(0.3))
        arbiter.post(islandActivity("claude.done", .claude, .transient(seconds: 4)), now: at(0.4))
        let queued = arbiter.presentation().queued.map(\.id)
        #expect(queued == ["claude.done", "clipboard.captured", "windows.snapped"])
    }

    @Test func overflowAmongEqualRanksDropsTheOldest() {
        var arbiter = IslandArbiter()
        arbiter.post(volume, now: at(0))
        for (i, id) in ["autopilot.done", "automation.ran", "claude.done", "claude.done.second"].enumerated() {
            arbiter.post(islandActivity(id, .claude, .transient(seconds: 3)), now: at(0.1 + Double(i) * 0.1))
        }
        let queued = Set(arbiter.presentation().queued.map(\.id))
        #expect(queued == ["automation.ran", "claude.done", "claude.done.second"])
    }

    // MARK: Rules 1, 2, 5

    @Test func ongoingReturnsAfterTransient() {
        var arbiter = IslandArbiter()
        arbiter.post(timerRunning, now: at(0))
        #expect(arbiter.presentation().primary?.id == "timer.running.tea")
        arbiter.post(volume, now: at(1))
        #expect(arbiter.presentation().primary?.id == "audio.volume")
        #expect(arbiter.presentation().badges.map(\.id) == ["timer.running.tea"])
        arbiter.advance(now: at(2.6))
        #expect(arbiter.presentation().primary?.id == "timer.running.tea")
        #expect(arbiter.presentation().badges.isEmpty)
    }

    @Test func higherRankedTransientWaitsForMinimumDwell() {
        var arbiter = IslandArbiter()
        arbiter.post(volume, now: at(0))
        arbiter.post(plug, now: at(0.3))
        #expect(arbiter.presentation().primary?.id == "audio.volume")
        #expect(arbiter.nextDeadline == at(0.8))
        arbiter.advance(now: at(0.8))
        #expect(arbiter.presentation().primary?.id == "power.plug")
        // The displaced volume waits and shows after the plug while it is under 5 s old.
        #expect(arbiter.presentation().queued.map(\.id) == ["audio.volume"])
        arbiter.advance(now: at(4.8))
        #expect(arbiter.presentation().primary?.id == "audio.volume")
        arbiter.advance(now: at(6.4))
        #expect(arbiter.presentation().isIdle)
    }

    @Test func higherRankedTransientAfterDwellReplacesAtOnce() {
        var arbiter = IslandArbiter()
        arbiter.post(snap, now: at(0))
        arbiter.post(volume, now: at(0.85))
        #expect(arbiter.presentation().primary?.id == "audio.volume")
    }

    @Test func lowerRankedTransientWaitsForTheEnd() {
        var arbiter = IslandArbiter()
        arbiter.post(plug, now: at(0))
        arbiter.post(volume, now: at(1))
        arbiter.advance(now: at(2))
        #expect(arbiter.presentation().primary?.id == "power.plug")
        arbiter.advance(now: at(4))
        #expect(arbiter.presentation().primary?.id == "audio.volume")
    }

    @Test func equalRankPrefersTheMostRecent() {
        var arbiter = IslandArbiter()
        arbiter.post(plug, now: at(0))
        arbiter.post(islandActivity("audio.route", .audio, .transient(seconds: 3)), now: at(0.5))
        arbiter.post(volume, now: at(1))
        arbiter.advance(now: at(4))
        #expect(arbiter.presentation().primary?.id == "audio.volume")
    }

    @Test func urgentWinsOverOngoingAndTransientAndExpires() {
        var arbiter = IslandArbiter()
        arbiter.post(charging, now: at(0))
        arbiter.post(islandActivity("power.critical", .power, .transient(seconds: 8), urgency: .urgent), now: at(1))
        #expect(arbiter.presentation().primary?.id == "power.critical")
        arbiter.post(volume, now: at(2))
        #expect(arbiter.presentation().primary?.id == "power.critical")
        #expect(arbiter.nextDeadline == at(7))   // the queued volume ages out first
        arbiter.advance(now: at(9))
        #expect(arbiter.presentation().primary?.id == "power.charging")
    }

    @Test func urgentClassComesFromTheTableNotTheFeature() {
        var arbiter = IslandArbiter()
        arbiter.post(islandActivity("claude.done", .claude, .transient(seconds: 4), urgency: .urgent), now: at(0))
        #expect(arbiter.presentation().primaryClass == .transient)
        let needsYou = islandActivity("autopilot.needsYou", .autopilot, .ongoing)
        arbiter.post(needsYou, now: at(0.1))
        #expect(arbiter.presentation().primary?.id == "autopilot.needsYou")
        #expect(arbiter.presentation().primaryClass == .urgent)
    }

    @Test func dismissingAnUrgentTimerReturnsToTheRest() {
        var arbiter = IslandArbiter()
        arbiter.post(timerRunning, now: at(0))
        arbiter.post(timerFinished, now: at(1))
        arbiter.end(id: "timer.running.tea", now: at(1))
        arbiter.end(id: "timer.finished.tea", now: at(3))   // Dismiss, long before 60 s
        #expect(arbiter.presentation().isIdle)
    }

    // MARK: Rule 3 and 4

    @Test func badgesAreTwoOtherOngoingInRankOrder() {
        var arbiter = IslandArbiter()
        arbiter.post(calendar, now: at(0))
        arbiter.post(timerRunning, now: at(1))
        arbiter.post(charging, now: at(2))
        arbiter.post(islandActivity("keepAwake.active", .keepAwake, .ongoing), now: at(3))
        let p = arbiter.presentation()
        #expect(p.primary?.id == "power.charging")
        #expect(p.badges.map(\.id) == ["timer.running.tea", "calendar.next"])
        #expect(p.trayRows.map(\.id) == ["timer.running.tea", "calendar.next", "keepAwake.active"])
    }

    @Test func privacyAlwaysHoldsABadgeSlot() {
        var arbiter = IslandArbiter()
        arbiter.post(islandActivity("autopilot.needsYou", .autopilot, .ongoing), now: at(0))
        arbiter.post(islandActivity("automation.confirm", .automation, .ongoing), now: at(1))
        arbiter.post(charging, now: at(2))
        arbiter.post(mic, now: at(3))
        let p = arbiter.presentation()
        #expect(p.primary?.id == "automation.confirm")
        #expect(p.badges.map(\.id) == ["autopilot.needsYou", "privacy.mic"])
    }

    @Test func micAndCameraBothKeepBadgesWhileATimerIsPrimary() {
        var arbiter = IslandArbiter()
        arbiter.post(mic, now: at(0))
        arbiter.post(camera, now: at(0))
        arbiter.post(timerFinished, now: at(1))
        arbiter.post(charging, now: at(2))
        let p = arbiter.presentation()
        #expect(p.primary?.id == "timer.finished.tea")
        #expect(Set(p.badges.map(\.id)) == ["privacy.mic", "privacy.camera"])
    }

    @Test func badgeOnlyActivityIsPrimaryOnlyWhenNothingElseIsLive() {
        var arbiter = IslandArbiter()
        let awake = islandActivity("keepAwake.active", .keepAwake, .ongoing)
        arbiter.post(awake, now: at(0))
        #expect(arbiter.presentation().primary?.id == "keepAwake.active")
        arbiter.post(calendar, now: at(1))
        #expect(arbiter.presentation().primary?.id == "calendar.next")
        #expect(arbiter.presentation().badges.map(\.id) == ["keepAwake.active"])
    }

    @Test func startTransientDoesNotRepeatItsOwnOngoingAsABadge() {
        var arbiter = IslandArbiter()
        arbiter.post(mic, now: at(0))
        arbiter.post(islandActivity("privacy.mic.started", .privacy, .transient(seconds: 3)), now: at(0))
        let p = arbiter.presentation()
        #expect(p.primary?.id == "privacy.mic.started")
        #expect(p.badges.isEmpty)
    }

    // MARK: Rules 6 and 7

    @Test func queuedTransientOlderThanFiveSecondsIsDropped() {
        var arbiter = IslandArbiter()
        arbiter.post(volume, now: at(0))
        arbiter.post(snap, now: at(0.2))
        // The user holds the volume key: every post coalesces and restarts the volume clock.
        var t = 0.5
        while t <= 5.5 {
            arbiter.post(volume, now: at(t))
            t += 0.5
        }
        #expect(arbiter.presentation().queued.isEmpty)
        arbiter.advance(now: at(7.1))
        #expect(arbiter.presentation().isIdle)
    }

    @Test func coalescingUpdatesInPlaceAndRestartsTheClock() {
        var arbiter = IslandArbiter()
        arbiter.post(volume, now: at(0))
        let louder = islandActivity("audio.volume", .audio, .transient(seconds: 1.6), readout: .level(0.8))
        arbiter.post(louder, now: at(1))
        #expect(arbiter.nextDeadline == at(2.6))
        arbiter.advance(now: at(2))
        #expect(arbiter.presentation().primary?.activity.readout == .level(0.8))
        // The bus's own expiry (2.6 s, it also restarts on a re-post) matches the arbiter's.
        arbiter.expire(id: "audio.volume", now: at(2.6))
        #expect(arbiter.presentation().isIdle)
    }

    @Test func coalescingAQueuedTransientRestartsItsAge() {
        var arbiter = IslandArbiter()
        arbiter.post(plug, now: at(0))
        arbiter.post(snap, now: at(0.1))
        arbiter.post(snap, now: at(3.0))   // outside the 2 s window: coalesces into the queued copy
        arbiter.advance(now: at(5.5))      // 5.4 s after the first post, 2.5 s after the update
        #expect(arbiter.presentation().primary?.id == "windows.snapped")
    }

    @Test func explicitEndRemovesAShowingTransientEarly() {
        var arbiter = IslandArbiter()
        arbiter.post(plug, now: at(0))
        arbiter.post(volume, now: at(0.5))
        arbiter.end(id: "power.plug", now: at(1))
        #expect(arbiter.presentation().primary?.id == "audio.volume")
    }

    @Test func screenCapturesRankBesideClipboardCapturesAndHaveTheirOwnSwitch() {
        let ocr = islandActivity("capture.ocr", .capture, .transient(seconds: 3))
        #expect(IslandRanking.rank(of: ocr).rank == 7)
        #expect(IslandRanking.rank(of: ocr).isQuietInFocus)
        #expect(IslandKinds.switchable(focusAvailable: false).contains(.capture))
        #expect(IslandKinds.title(.capture) == "Text from screen")
    }

    // MARK: Rules 8, 9, 11

    @Test func noEchoWhileTheSurfaceIsVisible() {
        var config = IslandArbiter.Config()
        config.visibleSurfaces = [.clipboard, .claude]
        var arbiter = IslandArbiter(config: config)
        arbiter.post(clipboard, now: at(0))
        arbiter.post(islandActivity("claude.streaming", .claude, .ongoing), now: at(0))
        #expect(arbiter.presentation().isIdle)
    }

    @Test func quietInFocusSuppressesRanksSevenAndEightButNotUrgent() {
        var config = IslandArbiter.Config()
        config.focusActive = true
        var arbiter = IslandArbiter(config: config)
        arbiter.post(clipboard, now: at(0))
        arbiter.post(snap, now: at(0))
        #expect(arbiter.presentation().isIdle)
        arbiter.post(volume, now: at(0.1))
        #expect(arbiter.presentation().primary?.id == "audio.volume")
        arbiter.post(timerFinished, now: at(0.2))
        #expect(arbiter.presentation().primary?.id == "timer.finished.tea")

        config.quietInFocus = false
        var loud = IslandArbiter(config: config)
        loud.post(clipboard, now: at(0))
        #expect(loud.presentation().primary?.id == "clipboard.captured")
    }

    @Test func disabledKindIsSuppressedAndDroppedWhenSwitchedOff() {
        var config = IslandArbiter.Config()
        config.disabledKinds = [.windowSnap]
        var arbiter = IslandArbiter(config: config)
        arbiter.post(snap, now: at(0))
        #expect(arbiter.presentation().isIdle)
        arbiter.post(timerRunning, now: at(1))
        #expect(arbiter.presentation().primary?.id == "timer.running.tea")
        config.disabledKinds = [.timer]
        arbiter.update(config: config, now: at(2))
        #expect(arbiter.presentation().isIdle)
    }

    // MARK: Notices

    @Test func noticeShowsAsATransientOpensTheTrayOnceThenBecomesABadge() {
        var arbiter = IslandArbiter()
        arbiter.post(timerRunning, now: at(0))
        let notice = islandActivity("notice.readout.full", .notice, .ongoing)
        arbiter.post(notice, now: at(1))
        #expect(arbiter.presentation().primary?.id == "notice.readout.full")
        let open1 = arbiter.consumeAutoOpen()
        #expect(open1)
        let open2 = arbiter.consumeAutoOpen()
        #expect(!open2)
        arbiter.post(notice, now: at(2))                // a re-post does not repeat the transient
        let open3 = arbiter.consumeAutoOpen()
        #expect(!open3)
        arbiter.advance(now: at(9))
        let p = arbiter.presentation()
        #expect(p.primary?.id == "timer.running.tea")
        #expect(p.badges.map(\.id) == ["notice.readout.full"])
        arbiter.end(id: "notice.readout.full", now: at(10))
        #expect(arbiter.presentation().badges.isEmpty)
    }

    @Test func ambientAlertIsANoticeTransient() {
        var arbiter = IslandArbiter()
        arbiter.post(volume, now: at(0))
        arbiter.post(islandActivity("ambient.alert", .notice, .transient(seconds: 8)), now: at(0.9))
        #expect(arbiter.presentation().primary?.id == "ambient.alert")
        let open4 = arbiter.consumeAutoOpen()
        #expect(open4)
    }

    // MARK: Notices, round 2

    /// C14: `reset()` (unlock, wake) cleared the echo record, so every notice replayed.
    @Test func resetKeepsTheEchoSoANoticeDoesNotReplayAfterUnlock() {
        var arbiter = IslandArbiter()
        let notice = islandActivity("notice.readout.full", .notice, .ongoing)
        arbiter.post(notice, now: at(0))
        let first = arbiter.consumeAutoOpen()
        #expect(first)
        arbiter.reset()
        arbiter.post(notice, now: at(100))              // rebuilt from the bus after the unlock
        let replayed = arbiter.consumeAutoOpen()
        #expect(!replayed)
        #expect(arbiter.presentation().queued.isEmpty)
        // Ended and shown again is a new notice.
        arbiter.end(id: "notice.readout.full", now: at(101))
        arbiter.post(notice, now: at(102))
        let again = arbiter.consumeAutoOpen()
        #expect(again)
        // Switching the feature off forgets everything.
        arbiter.reset()
        arbiter.forgetEchoes()
        arbiter.post(notice, now: at(200))
        let afterOff = arbiter.consumeAutoOpen()
        #expect(afterOff)
    }

    /// C15: a notice with buttons dropped to a badge (rank 12) once its echo ran.
    @Test func aNoticeWithActionsStaysPrimaryUntilAnswered() {
        var arbiter = IslandArbiter()
        arbiter.post(timerRunning, now: at(0))
        let action = ActivityAction(id: "ok", title: "OK", symbol: "") {}
        let notice = Activity(id: "notice.ask", kind: .notice, lifetime: .ongoing, glyph: ActivityGlyph(symbol: "circle"),
                              title: "Ask", actions: [action])
        arbiter.post(notice, now: at(1))
        arbiter.advance(now: at(20))                    // long after the 8 s echo
        let p = arbiter.presentation()
        #expect(p.primary?.id == "notice.ask")
        #expect(p.trayRows.map(\.id) == ["timer.running.tea"])
        arbiter.end(id: "notice.ask", now: at(21))
        #expect(arbiter.presentation().primary?.id == "timer.running.tea")
    }

    @Test func aNoticeWithoutActionsStillDropsToABadge() {
        var arbiter = IslandArbiter()
        arbiter.post(timerRunning, now: at(0))
        arbiter.post(islandActivity("notice.info", .notice, .ongoing), now: at(1))
        arbiter.advance(now: at(20))
        #expect(arbiter.presentation().primary?.id == "timer.running.tea")
        #expect(arbiter.presentation().badges.map(\.id) == ["notice.info"])
    }

    /// C13: an urgent notice without a lifetime held off every transient forever.
    @Test func anUrgentNoticeExpiresSoTransientsShowAgain() {
        var arbiter = IslandArbiter()
        arbiter.post(islandActivity("notice.stuck", .notice, .ongoing, urgency: .urgent), now: at(0))
        #expect(arbiter.presentation().primary?.id == "notice.stuck")
        #expect(arbiter.nextDeadline == at(Notice.urgentExpirySeconds))
        arbiter.post(volume, now: at(1))
        #expect(arbiter.presentation().primary?.id == "notice.stuck")   // blocks transients while it lasts
        arbiter.advance(now: at(Notice.urgentExpirySeconds + 1))
        #expect(arbiter.presentation().isIdle)
        arbiter.post(volume, now: at(Notice.urgentExpirySeconds + 2))
        #expect(arbiter.presentation().primary?.id == "audio.volume")
    }

    @Test func anUrgentNoticeWithALifetimeKeepsIt() {
        var arbiter = IslandArbiter()
        arbiter.post(islandActivity("notice.u", .notice, .transient(seconds: 30), urgency: .urgent), now: at(0))
        #expect(arbiter.nextDeadline == at(30))
    }

    /// C16: notices ignored Focus.
    @Test func aNoticeNeverOpensTheTrayWhileFocusIsOn() {
        var config = IslandArbiter.Config()
        config.focusActive = true
        var arbiter = IslandArbiter(config: config)
        arbiter.post(islandActivity("notice.a", .notice, .ongoing), now: at(0))
        arbiter.post(islandActivity("ambient.alert.1", .notice, .transient(seconds: 8)), now: at(1))
        #expect(arbiter.presentation().primary != nil)      // still shown in the wings
        let inFocus = arbiter.consumeAutoOpen()
        #expect(!inFocus)
        config.focusActive = false
        arbiter.update(config: config, now: at(2))
        arbiter.post(islandActivity("notice.b", .notice, .ongoing), now: at(3))
        let afterFocus = arbiter.consumeAutoOpen()
        #expect(afterFocus)
    }

    // MARK: Lock

    @Test func discardTransientsKeepsOngoing() {
        var arbiter = IslandArbiter()
        arbiter.post(timerRunning, now: at(0))
        arbiter.post(volume, now: at(1))
        arbiter.post(timerFinished, now: at(1))
        arbiter.discardTransients()
        #expect(arbiter.presentation().primary?.id == "timer.running.tea")
        #expect(arbiter.nextDeadline == nil)
    }

    // MARK: Ranking

    @Test func rankingTableMatchesPrefixes() {
        #expect(IslandRanking.rank(of: timerFinished).rank == 1)
        #expect(IslandRanking.rank(of: islandActivity("timer.running.pomodoro", .timer, .ongoing)).rank == 5)
        #expect(IslandRanking.rank(of: islandActivity("stopwatch.running", .timer, .ongoing)).rank == 5)
        #expect(IslandRanking.rank(of: islandActivity("calendar.soon", .calendar, .transient(seconds: 3))).rank == 10)
        #expect(IslandRanking.rank(of: islandActivity("timer.runningish", .timer, .ongoing)).rank == 5)   // unknown ID: by kind
        #expect(IslandRanking.rank(of: islandActivity("weird.thing", .bluetooth, .ongoing)).rank == 9)
        #expect(IslandRanking.rank(of: islandActivity("mic.muted", .keepAwake, .ongoing)).badgeOnly)
        #expect(IslandRanking.rank(of: clipboard).isRateLimited)
        #expect(IslandRanking.rank(of: clipboard).isQuietInFocus)
        #expect(!IslandRanking.rank(of: volume).isQuietInFocus)
    }

    /// The IDs the merged feature targets post (QalmControl, QalmAutopilotUI, QalmWindows ...).
    @Test func rankingCoversTheMergedFeatureIDs() {
        #expect(IslandRanking.rank(of: islandActivity("control.keepAwake", .keepAwake, .ongoing)).badgeOnly)
        #expect(IslandRanking.rank(of: islandActivity("control.micMuted", .audio, .ongoing)).badgeOnly)
        #expect(IslandRanking.rank(of: islandActivity("control.dim", .brightness, .ongoing)).badgeOnly)
        #expect(IslandRanking.rank(of: islandActivity("automation.paused", .automation, .ongoing)).badgeOnly)
        #expect(IslandRanking.rank(of: islandActivity("autopilot.plan", .autopilot, .ongoing)).islandClass == .ongoing)
        #expect(IslandRanking.rank(of: islandActivity("windows.layout", .windowSnap, .transient(seconds: 1))).rank == 8)
        #expect(IslandRanking.rank(of: islandActivity("claude.ask", .claude, .transient(seconds: 15))).rank == 6)
    }
}
