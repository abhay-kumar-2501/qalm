import Foundation
import QalmCore
import Testing
@testable import QalmAutomations

private let below20 = Trigger(type: "battery.below", params: ["percent": .number(20)])
private let lidClosed = Trigger(type: "lid.closed")

/// Triggers, conditions, debounce, pause and stop, against `FakeSensorHub`.
@MainActor @Suite struct EngineFiringTests {
    @Test func aTriggerRunsItsActionsThroughTheVerbRegistryAsThatRule() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.publish("battery.percent", .number(50))
        h.engine.start()
        let rule = h.addRule(trigger: below20)
        h.publish("battery.percent", .number(19))
        await h.settle()
        #expect(h.recorder.calls == [RecordedCall(verb: "test.benign", params: [:], initiator: .automation(ruleID: rule.id))])
        #expect(h.engine.runLog.count == 1)
        #expect(h.engine.runLog[0].result == .ran)
        #expect(h.engine.runLog[0].trigger == HUDFormat.value(19, unit: .percent))
    }

    @Test func aConditionAlreadyTrueAtLaunchEnableOrResumeDoesNotFire() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.publish("battery.percent", .number(10))
        h.engine.start()
        h.addRule(trigger: below20)
        h.publish("battery.percent", .number(9))
        await h.settle()
        #expect(h.recorder.runs.isEmpty)
        // Pause, the condition stays true, resume: still nothing.
        h.engine.setPaused(true)
        h.engine.setPaused(false)
        h.publish("battery.percent", .number(8))
        await h.settle()
        #expect(h.recorder.runs.isEmpty)
        // A real new edge does fire.
        h.publish("battery.percent", .number(40))
        h.publish("battery.percent", .number(15))
        await h.settle()
        #expect(h.recorder.runs == ["test.benign"])
    }

    @Test func theTriggerMustHoldForTheDebounce() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.publish("battery.percent", .number(50))
        h.engine.start()
        h.addRule(trigger: below20, limits: RuleLimits(debounceSeconds: 2, cooldownSeconds: 0, maxPerHour: 100))
        h.publish("battery.percent", .number(19))
        await h.advance(1)
        h.publish("battery.percent", .number(30))        // falls away before 2 s
        await h.advance(5)
        #expect(h.recorder.runs.isEmpty)
        h.publish("battery.percent", .number(19))
        await h.advance(1)
        #expect(h.recorder.runs.isEmpty)
        await h.advance(1.5)
        #expect(h.recorder.runs == ["test.benign"])
    }

    @Test func allConditionsMustHold() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.publish("battery.percent", .number(50))
        h.publish("power.source", .text("ac"))
        h.engine.start()
        let rule = h.addRule(trigger: below20, conditions: [.leaf("power.source", .equal, .string("battery"))])
        h.publish("battery.percent", .number(19))
        await h.settle()
        #expect(h.recorder.runs.isEmpty)
        #expect(h.engine.runLog.isEmpty)                  // an unmet condition is not a run
        h.publish("battery.percent", .number(40))
        h.publish("power.source", .text("battery"))
        h.publish("battery.percent", .number(19))
        await h.settle()
        #expect(h.recorder.runs == ["test.benign"])
        _ = rule
    }

    @Test func notRunWithinMinutesUsesTheRulesOwnHistory() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.publish("battery.percent", .number(50))
        h.engine.start()
        h.addRule(trigger: below20, conditions: [.notRunWithin(minutes: 10)])
        h.publish("battery.percent", .number(19))
        await h.settle()
        h.publish("battery.percent", .number(40))
        await h.advance(120)
        h.publish("battery.percent", .number(19))
        await h.settle()
        #expect(h.recorder.runs.count == 1)
        h.publish("battery.percent", .number(40))
        await h.advance(600)
        h.publish("battery.percent", .number(19))
        await h.settle()
        #expect(h.recorder.runs.count == 2)
    }

    // MARK: Pause and stop

    @Test func whilePausedNothingIsSubscribedNothingFiresAndTheLogStaysEmpty() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.publish("battery.percent", .number(50))
        h.engine.start()
        h.addRule(trigger: below20)
        #expect(h.hub.activeSubscriptions.count == 1)
        h.engine.setPaused(true)
        #expect(h.engine.isPaused)
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(h.hub.load == .idle)
        for percent in [19.0, 40, 10, 50, 5] { h.publish("battery.percent", .number(percent)) }
        await h.settle()
        #expect(h.recorder.runs.isEmpty)
        #expect(h.engine.runLog.isEmpty)
        // Resuming fires nothing retroactively: the latest value (5) is already true.
        h.engine.setPaused(false)
        await h.settle()
        #expect(h.recorder.runs.isEmpty)
        #expect(h.hub.activeSubscriptions.count == 1)
    }

    @Test func thePausedStateIsTheSettingAndShowsAnIslandBadge() async {
        let h = Harness()
        h.engine.start()
        #expect(!h.activities.current.contains { $0.id == "automation.paused" })
        h.context.settings.set(AutomationEngine.pausedKey, true)      // as the menu or the Island does
        #expect(h.engine.isPaused)
        let badge = h.activities.current.first { $0.id == "automation.paused" }
        #expect(badge?.title == "RULES PAUSED")
        badge?.actions.first { $0.id == "resume" }?.run()
        #expect(!h.engine.isPaused)
        #expect(h.context.settings.get(AutomationEngine.pausedKey) == false)
        #expect(!h.activities.current.contains { $0.id == "automation.paused" })
    }

    @Test func startingPausedHoldsNoSubscription() {
        let h = Harness()
        h.addVerb("test.benign")
        h.context.settings.set(AutomationEngine.pausedKey, true)
        h.engine.start()
        h.addRule(trigger: below20)
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(h.engine.status(of: h.engine.rules[0]) == .paused)
        h.engine.stop()
    }

    @Test func stopHaltsEverything() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.addVerb("test.outward", effect: .outward)
        h.publish("battery.percent", .number(50))
        h.engine.start()
        h.addRule("debounced", trigger: below20, limits: RuleLimits(debounceSeconds: 2, cooldownSeconds: 0, maxPerHour: 100))
        let asking = h.engine.add(Rule(name: "asks", trigger: lidClosed, actions: [ActionSpec(verb: "test.outward")],
                                       limits: RuleLimits(debounceSeconds: 0, cooldownSeconds: 0, maxPerHour: 100), confirm: .askEveryTime))
        _ = h.engine.setEnabled(asking.id, true)
        h.publish("lid.closed", .flag(false))
        h.engine.reconcile()
        h.publish("lid.closed", .flag(true))
        h.publish("battery.percent", .number(19))                 // debounce timer now pending
        await h.settle()
        #expect(h.scheduler.pendingCount >= 1)
        #expect(h.notices.shown.contains { $0.id.hasPrefix("automation.confirm.") })

        h.engine.stop()
        #expect(!h.engine.isRunning)
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(h.scheduler.pendingCount == 0)
        #expect(h.notices.dismissed.contains { $0.hasPrefix("automation.confirm.") })
        h.publish("battery.percent", .number(40))
        h.publish("battery.percent", .number(10))
        h.publish("lid.closed", .flag(false))
        h.publish("lid.closed", .flag(true))
        await h.advance(600)
        #expect(h.recorder.runs.isEmpty)
        #expect(h.engine.runLog.isEmpty)
    }

    @Test func disablingARuleDropsItsSubscription() {
        let h = Harness()
        h.addVerb("test.benign")
        h.engine.start()
        let rule = h.addRule(trigger: below20)
        #expect(h.hub.activeSubscriptions.count == 1)
        _ = h.engine.setEnabled(rule.id, false)
        #expect(h.hub.activeSubscriptions.isEmpty)
    }

    // MARK: Zero extra idle cost

    @Test func eightEnabledRulesCostNothingWhileIdle() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.engine.start()
        let triggers: [Trigger] = [
            Trigger(type: "power.unplugged"), below20, Trigger(type: "thermal.reaches"), Trigger(type: "display.externalConnected"),
            lidClosed, Trigger(type: "audio.airpodsConnected"), Trigger(type: "mic.started"), Trigger(type: "app.launched"),
        ]
        for (n, trigger) in triggers.enumerated() { h.addRule("Rule \(n)", trigger: trigger) }
        #expect(h.engine.rules.filter(\.enabled).count == 8)
        #expect(!h.hub.activeSubscriptions.isEmpty)
        #expect(h.hub.activeSubscriptions.allSatisfy { $0.demand == .passive })
        #expect(h.hub.load == .idle)                       // the same SensorLoad as with the feature off
        #expect(h.scheduler.pendingCount == 0)             // no timer belongs to the engine
        await h.advance(600)
        #expect(h.hub.load == .idle)
        for leaf in h.hub.activeSubscriptions.flatMap(\.ids) { #expect(h.hub.activeDemand(for: leaf) == .passive) }
    }

    @Test func onlyTimeIdleAndCalendarRulesHoldATimer() {
        let h = Harness()
        h.addVerb("test.benign")
        h.engine.start()
        h.addRule("battery", trigger: below20)
        #expect(h.scheduler.pendingCount == 0)
        h.addRule("daily", trigger: Trigger(type: "time.at", params: ["time": .string("18:00")]))
        #expect(h.scheduler.pendingCount == 1)
        h.addRule("idle", trigger: Trigger(type: "idle.for", params: ["minutes": .number(30)]))
        #expect(h.scheduler.pendingCount == 2)
        #expect(h.hub.load == .idle)
        h.engine.setPaused(true)
        #expect(h.scheduler.pendingCount == 0)
    }

    // MARK: Time, idle and calendar

    // A clock rule firing at its time: EngineTimeTests.aClockRuleFiresAtItsTimeAndRearms (pinned time zone).

    @Test func everyNHoursFiresOnItsInterval() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.engine.start()
        h.addRule(trigger: Trigger(type: "time.every", params: ["hours": .number(2)]))
        await h.advance(7199)
        #expect(h.recorder.runs.isEmpty)
        await h.advance(2)
        #expect(h.recorder.runs.count == 1)
        await h.advance(7200)
        #expect(h.recorder.runs.count == 2)
    }

    @Test func idleFiresOnceAndIsRearmedByActivity() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.engine.start()
        h.idle = 0
        h.addRule(trigger: Trigger(type: "idle.for", params: ["minutes": .number(10)]))
        h.idle = 120                                        // the user touched the Mac 2 minutes into the wait
        await h.advance(600)                                 // fires early: idle is only 120 s, re-arms
        #expect(h.recorder.runs.isEmpty)
        h.idle = 700
        await h.advance(480)
        #expect(h.recorder.runs == ["test.benign"])
        await h.advance(600)                                 // still idle: no second run
        #expect(h.recorder.runs.count == 1)
        h.idle = 5                                           // activity, then idle again
        await h.advance(600)
        h.idle = 900
        await h.advance(600)
        #expect(h.recorder.runs.count == 2)
    }

    @Test func idleAlreadyLongAtEnableDoesNotFire() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.engine.start()
        h.idle = 5000
        h.addRule(trigger: Trigger(type: "idle.for", params: ["minutes": .number(10)]))
        await h.advance(1300)
        #expect(h.recorder.runs.isEmpty)
    }

    @Test func aCalendarRuleSchedulesOneTimerForTheNextEvent() async {
        let h = Harness()
        h.addVerb("test.benign")
        let start = h.clock.addingTimeInterval(1800)
        h.publish("system.calendar.nextEvent", .text("\(start.timeIntervalSince1970)\tStandup\tWork"))
        h.engine.start()
        h.addRule(trigger: Trigger(type: "calendar.eventStarts", params: ["minutesBefore": .number(5), "title": .string("stand")]))
        #expect(h.scheduler.pendingCount == 1)
        await h.advance(1499)
        #expect(h.recorder.runs.isEmpty)
        await h.advance(2)
        #expect(h.recorder.runs == ["test.benign"])
        // A title that does not match arms nothing.
        h.engine.stop()
    }

    // MARK: Failure and order

    @Test func aFailureStopsTheRestUnlessContinueOnError() async {
        let h = Harness()
        h.addVerb("a.fail", result: .failed("no device"))
        h.addVerb("b.ok")
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        h.addRule("stops", trigger: lidClosed, actions: [ActionSpec(verb: "a.fail"), ActionSpec(verb: "b.ok")])
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs == ["a.fail"])
        let entry = h.engine.runLog[0]
        #expect(entry.result == .failed)
        #expect(entry.actions.map(\.outcome) == [.failed, .skipped])
        #expect(entry.actions[0].detail == "no device")

        h.publish("lid.closed", .flag(false))
        h.addRule("continues", trigger: lidClosed, actions: [ActionSpec(verb: "a.fail", continueOnError: true), ActionSpec(verb: "b.ok")])
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs == ["a.fail", "a.fail", "a.fail", "b.ok"])   // the first rule stops again; the second continues
    }

    @Test func aMissingVerbFailsWithTheFeatureIsOffReason() async {
        let h = Harness()
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let rule = h.engine.add(Rule(name: "ghost", trigger: lidClosed, actions: [ActionSpec(verb: "nope.missing")],
                                     limits: RuleLimits(debounceSeconds: 0, cooldownSeconds: 0, maxPerHour: 10)))
        #expect(h.engine.setEnabled(rule.id, true) != .enabled)     // setup problem: not available
        #expect(h.engine.setupProblems(of: rule).contains { $0.contains("nope.missing") })
    }

    @Test func parametersAreValidatedByTheRegistryBeforeRunning() async {
        let h = Harness()
        h.addVerb("test.vol", parameters: [VerbParameter(name: "level", title: "Level", kind: .number(0...100))])
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let rule = h.engine.add(Rule(name: "vol", trigger: lidClosed,
                                     actions: [ActionSpec(verb: "test.vol", params: ["level": .number(500)])],
                                     limits: RuleLimits(debounceSeconds: 0, cooldownSeconds: 0, maxPerHour: 10)))
        #expect(!h.engine.setupProblems(of: rule).isEmpty)
        h.engine.update({ var r = rule; r.enabled = true; return r }())    // forced on, as an edited file might be
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs.isEmpty)
        #expect(h.engine.runLog.first?.actions.first?.outcome == .failed)
    }

    // MARK: Persistence

    @Test func rulesAndTheLogPersistAcrossAnEngineRestart() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let rule = h.addRule(trigger: lidClosed)
        h.publish("lid.closed", .flag(true))
        await h.settle()
        h.engine.stop()
        let again = AutomationEngine(context: h.context, store: h.store, scheduler: h.scheduler, now: { h.clock })
        again.start()
        #expect(again.rules.map(\.id) == [rule.id])
        #expect(again.rules[0].enabled)
        #expect(again.runLog.count == 1)
        again.stop()
    }
}

/// Rate limits and the loop guard.
@MainActor @Suite struct EngineLimitTests {
    @Test func aTriggerToggledAHundredTimesRunsOnlyTheAllowedNumberAndTheRestAreLogged() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let rule = h.addRule(trigger: lidClosed, limits: RuleLimits(debounceSeconds: 0, cooldownSeconds: 0, maxPerHour: 12))
        for _ in 0..<100 {
            h.publish("lid.closed", .flag(true))
            h.publish("lid.closed", .flag(false))
        }
        await h.settle()
        #expect(h.recorder.runs.count == 12)
        let limited = h.engine.runLog.filter { $0.result == .rateLimited }
        #expect(limited.count == 88)
        #expect(limited[0].actions[0].detail?.contains("12 runs an hour") == true)
        #expect(h.engine.status(of: h.engine.rule(rule.id)!) == .rateLimited)
        // An hour later the budget is back.
        await h.advance(3601)
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs.count == 13)
    }

    @Test func theCooldownSpacesRunsOut() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        h.addRule(trigger: lidClosed, limits: RuleLimits(debounceSeconds: 0, cooldownSeconds: 60, maxPerHour: 12))
        h.publish("lid.closed", .flag(true))
        await h.settle()
        h.publish("lid.closed", .flag(false))
        await h.advance(30)
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs.count == 1)
        #expect(h.engine.runLog.last?.result == .rateLimited)
        h.publish("lid.closed", .flag(false))
        await h.advance(31)
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs.count == 2)
    }

    @Test func allRulesTogetherAreLimitedToSixtyAnHour() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        for n in 0..<6 {
            h.addRule("R\(n)", trigger: lidClosed, limits: RuleLimits(debounceSeconds: 0, cooldownSeconds: 0, maxPerHour: 100))
        }
        for _ in 0..<11 {
            h.publish("lid.closed", .flag(true))
            h.publish("lid.closed", .flag(false))
        }
        await h.settle()
        #expect(h.recorder.runs.count == 60)
        #expect(h.engine.runLog.filter { $0.result == .rateLimited }.count == 6)
    }

    @Test func aRuleThatChangesItsOwnTriggerLeafRunsOnceAndDoesNotRetrigger() async {
        let h = Harness()
        h.publish("audio.devices", .text("Speakers"))
        h.addVerb("test.switch", affects: ["audio.output.device", "audio.devices"]) { [unowned h] in
            h.publish("audio.devices", .text("Speakers\nSam's AirPods\nAirPods Max"))       // the switch changes the device list
        }
        h.engine.start()
        let rule = h.addRule(trigger: Trigger(type: "audio.outputConnected", params: ["name": .string("AirPods")]),
                             actions: [ActionSpec(verb: "test.switch")])
        h.publish("audio.devices", .text("Speakers\nSam's AirPods"))
        await h.settle()
        #expect(h.recorder.runs == ["test.switch"])
        #expect(h.engine.runLog.map(\.result).contains(.ran))
        #expect(h.engine.runLog.map(\.result) == [.loopGuarded, .ran])        // the second edge was ignored, then the run was logged
        // Within 10 s afterwards another edge on that leaf is still ignored for this rule.
        h.publish("audio.devices", .text("Speakers"))
        h.publish("audio.devices", .text("Speakers\nSam's AirPods"))
        await h.advance(5)
        #expect(h.recorder.runs.count == 1)
        #expect(h.engine.runLog.last?.result == .loopGuarded)
        // After the guard window it fires again.
        h.publish("audio.devices", .text("Speakers"))
        await h.advance(11)
        h.publish("audio.devices", .text("Speakers\nSam's AirPods"))
        await h.settle()
        #expect(h.recorder.runs.count == 2)
        _ = rule
    }

    @Test func twoRulesThatUndoEachOtherAreCutAtTheReturn() async {
        let h = Harness()
        h.publish("lid.closed", .flag(false))
        h.publish("audio.devices", .text("Speakers"))
        h.addVerb("a.act", affects: ["audio.devices"]) { [unowned h] in
            h.publish("audio.devices", .text("Speakers\nNew device"))
        }
        h.addVerb("b.act", affects: ["lid.closed"]) { [unowned h] in
            h.publish("lid.closed", .flag(false))
            h.publish("lid.closed", .flag(true))
        }
        h.engine.start()
        let a = h.addRule("A", trigger: lidClosed, actions: [ActionSpec(verb: "a.act")])
        h.addRule("B", trigger: Trigger(type: "audio.outputConnected"), actions: [ActionSpec(verb: "b.act")])
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs == ["a.act", "b.act"])
        let cut = h.engine.runLog.first { $0.result == .loopGuarded }
        #expect(cut?.ruleID == a.id)
        #expect(cut?.actions.first?.detail?.contains("already in it") == true)
    }

    @Test func aChainDeeperThanThreeIsCut() async {
        let h = Harness()
        h.publish("lid.closed", .flag(false))
        h.publish("network.vpn", .flag(false))
        h.publish("system.sessionLocked", .flag(false))
        h.publish("audio.input.inUse", .flag(false))
        h.addVerb("a.act", affects: ["network.vpn"]) { [unowned h] in h.publish("network.vpn", .flag(true)) }
        h.addVerb("b.act", affects: ["system.sessionLocked"]) { [unowned h] in h.publish("system.sessionLocked", .flag(true)) }
        h.addVerb("c.act", affects: ["audio.input.inUse"]) { [unowned h] in h.publish("audio.input.inUse", .flag(true)) }
        h.addVerb("d.act")
        h.engine.start()
        h.addRule("A", trigger: lidClosed, actions: [ActionSpec(verb: "a.act")])
        h.addRule("B", trigger: Trigger(type: "vpn.up"), actions: [ActionSpec(verb: "b.act")])
        h.addRule("C", trigger: Trigger(type: "system.locked"), actions: [ActionSpec(verb: "c.act")])
        h.addRule("D", trigger: Trigger(type: "mic.started"), actions: [ActionSpec(verb: "d.act")])
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs == ["a.act", "b.act", "c.act"])
        let cut = h.engine.runLog.first { $0.result == .loopGuarded }
        #expect(cut?.ruleName == "D")
        #expect(cut?.actions.first?.detail?.contains("deeper than 3") == true)
    }
}

// MARK: - Time: precise timers, wake and time zone changes, interval rhythm, storage safety

/// Counts the tolerance each one-shot asks for, then hands it to the harness's manual scheduler.
@MainActor private final class ToleranceScheduler: OneShotScheduling {
    let inner: ManualScheduler
    private(set) var tolerances: [OneShotTolerance] = []

    init(_ inner: ManualScheduler) { self.inner = inner }

    func schedule(after seconds: Double, _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        schedule(after: seconds, tolerance: .relaxed, body)
    }

    func schedule(after seconds: Double, tolerance: OneShotTolerance,
                  _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        tolerances.append(tolerance)
        return inner.schedule(after: seconds, body)
    }
}

/// Stands in for wake, unlock and clock or time zone change notifications.
@MainActor private final class FakeTimeJumps {
    private var handlers: [Int: @MainActor () -> Void] = [:]
    private var nextID = 0
    var observerCount: Int { handlers.count }

    func observe(_ handler: @escaping @MainActor () -> Void) -> ObservationToken {
        nextID += 1
        let id = nextID
        handlers[id] = handler
        return ObservationToken { [weak self] in
            performOnMain { _ = self?.handlers.removeValue(forKey: id) }
        }
    }

    func jump() { for handler in Array(handlers.values) { handler() } }
}

/// An engine on the harness with a pinned calendar (UTC, Gregorian) and fake time jumps. The
/// harness clock starts at Friday 15 January 2027, 08:00 UTC.
@MainActor private final class TimeRig {
    let h = Harness()
    let jumps = FakeTimeJumps()
    let scheduler: ToleranceScheduler
    var calendar: Calendar
    private(set) var engine: AutomationEngine!

    init() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        self.calendar = calendar
        scheduler = ToleranceScheduler(h.scheduler)
        h.addVerb("test.benign")
        engine = makeEngine()
    }

    private func makeEngine() -> AutomationEngine {
        AutomationEngine(context: h.context, store: h.store, scheduler: scheduler,
                         now: { [unowned self] in self.h.clock }, idleSeconds: { 0 },
                         scripts: ScriptInspector(digest: { _ in "v1" }, firstLines: { _ in nil }),
                         calendar: { [unowned self] in self.calendar },
                         observeTimeJumps: { [unowned self] in self.jumps.observe($0) })
    }

    /// Quits and launches again on the same files and settings.
    func relaunch() {
        engine.stop()
        engine = makeEngine()
        engine.start()
    }

    @discardableResult
    func add(_ name: String = "Rule", _ trigger: Trigger) -> Rule {
        let rule = engine.add(Rule(name: name, trigger: trigger, actions: [ActionSpec(verb: "test.benign")],
                                   limits: RuleLimits(debounceSeconds: 0, cooldownSeconds: 0, maxPerHour: 1000)))
        _ = engine.setEnabled(rule.id, true)
        return engine.rule(rule.id) ?? rule
    }

    /// The Mac sleeps: the wall clock moves on, the run-loop one-shots do not fire.
    func sleep(_ seconds: Double) { h.clock = h.clock.addingTimeInterval(seconds) }

    var runs: [String] { h.recorder.runs }
}

private func at(_ time: String) -> Trigger { Trigger(type: "time.at", params: ["time": .string(time)]) }
private func every(_ hours: Double) -> Trigger { Trigger(type: "time.every", params: ["hours": .number(hours)]) }

@MainActor @Suite struct EngineTimeTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // the harness clock: 08:00 UTC

    @Test func aClockRuleFiresAtItsTimeAndRearms() async {
        let rig = TimeRig()
        rig.engine.start()
        let rule = rig.add(at("09:00"))
        #expect(rig.engine.nextDue(of: rule.id) == t0.addingTimeInterval(3600))
        #expect(rig.h.scheduler.nextDelay == 3600)
        await rig.h.advance(3599)
        #expect(rig.runs.isEmpty)
        await rig.h.advance(1)
        #expect(rig.runs == ["test.benign"])
        #expect(rig.engine.nextDue(of: rule.id) == t0.addingTimeInterval(3600 + 86400))   // 09:00 the next day
        #expect(rig.h.scheduler.pendingCount == 1)
    }

    @Test func clockIntervalAndCalendarRulesArmPreciseTimers() {
        let rig = TimeRig()
        rig.h.publish("system.calendar.nextEvent", .text("\(t0.addingTimeInterval(1800).timeIntervalSince1970)\tStandup\tWork"))
        rig.engine.start()
        rig.add("clock", at("18:00"))
        rig.add("every", every(2))
        rig.add("calendar", Trigger(type: "calendar.eventStarts", params: ["minutesBefore": .number(5), "title": .string("stand")]))
        #expect(rig.h.scheduler.pendingCount == 3)
        #expect(!rig.scheduler.tolerances.isEmpty)
        #expect(rig.scheduler.tolerances.allSatisfy { $0 == .precise })
    }

    @Test func onlyTimedRulesListenForTimeJumps() {
        let rig = TimeRig()
        rig.engine.start()
        rig.add("lid", Trigger(type: "lid.closed"))
        #expect(rig.jumps.observerCount == 0)
        let clock = rig.add("clock", at("18:00"))
        #expect(rig.jumps.observerCount == 1)
        _ = rig.engine.setEnabled(clock.id, false)
        #expect(rig.jumps.observerCount == 0)
        rig.add("clock again", at("18:00"))
        rig.engine.setPaused(true)
        #expect(rig.jumps.observerCount == 0)
    }

    @Test func aWakeLongAfterTheTimeSkipsTheRunAndArmsTheNextOne() async {
        let rig = TimeRig()
        rig.engine.start()
        let rule = rig.add(at("09:00"))
        rig.sleep(3 * 3600)                                   // wakes at 11:00; the 09:00 one-shot stalled
        rig.jumps.jump()
        await rig.h.settle()
        #expect(rig.runs.isEmpty)
        let missed = rig.engine.runLog.last
        #expect(missed?.result == .skipped)
        #expect(missed?.actions.first?.detail == "Missed: the Mac was asleep or the clock changed")
        #expect(rig.engine.lastRun(of: rule.id) == nil)       // a missed run is not a run (limits ignore it)
        #expect(rig.engine.nextDue(of: rule.id) == t0.addingTimeInterval(3600 + 86400))
        await rig.h.advance(3600)                             // the stalled one-shot is gone, not late
        #expect(rig.runs.isEmpty)
    }

    @Test func aWakeWithinTwoMinutesOfTheTimeRunsItOnce() async {
        let rig = TimeRig()
        rig.engine.start()
        let rule = rig.add(at("09:00"))
        rig.sleep(3600 + 60)                                  // wakes at 09:01
        rig.jumps.jump()
        await rig.h.settle()
        #expect(rig.runs == ["test.benign"])
        #expect(rig.engine.nextDue(of: rule.id) == t0.addingTimeInterval(3600 + 86400))
        await rig.h.advance(3600)
        #expect(rig.runs.count == 1)
    }

    @Test func aCalendarReminderMissedWhileAsleepStillRunsBeforeTheEventStarts() async {
        let rig = TimeRig()
        let start = t0.addingTimeInterval(30 * 60)
        let event = MetricValue.text("\(start.timeIntervalSince1970)\tStandup\tWork")
        rig.h.publish("system.calendar.nextEvent", event)
        rig.engine.start()
        let rule = rig.add(Trigger(type: "calendar.eventStarts", params: ["minutesBefore": .number(10)]))
        #expect(rig.engine.nextDue(of: rule.id) == t0.addingTimeInterval(20 * 60))
        rig.sleep(25 * 60)                                    // wakes 5 minutes before the meeting
        rig.jumps.jump()
        await rig.h.settle()
        #expect(rig.runs == ["test.benign"])
        rig.h.publish("system.calendar.nextEvent", event)     // the same event again
        rig.engine.reconcile()
        await rig.h.advance(60)
        #expect(rig.runs.count == 1)                          // reminded once
    }

    @Test func aCalendarReminderFoundAfterTheEventStartedIsLoggedAsMissed() async {
        let rig = TimeRig()
        let start = t0.addingTimeInterval(30 * 60)
        rig.h.publish("system.calendar.nextEvent", .text("\(start.timeIntervalSince1970)\tStandup\tWork"))
        rig.engine.start()
        rig.add(Trigger(type: "calendar.eventStarts", params: ["minutesBefore": .number(10)]))
        rig.sleep(35 * 60)                                    // the meeting started 5 minutes ago
        rig.jumps.jump()
        await rig.h.settle()
        #expect(rig.runs.isEmpty)
        #expect(rig.engine.runLog.last?.result == .skipped)
    }

    @Test func aClockSetBackAMomentCannotRunAClockRuleTwice() async {
        let rig = TimeRig()
        rig.engine.start()
        let rule = rig.add(at("09:00"))
        rig.h.clock = t0.addingTimeInterval(3600 - 0.1)       // NTP moved the clock back: fires at 08:59:59.9
        rig.h.scheduler.advance(by: 3600)
        await rig.h.settle()
        #expect(rig.runs == ["test.benign"])
        #expect(rig.engine.nextDue(of: rule.id) == t0.addingTimeInterval(3600 + 86400))
        await rig.h.advance(60)
        #expect(rig.runs.count == 1)
    }

    @Test func aRuleDueWhenAnotherRuleIsEditedRunsInsteadOfMovingOn() async {
        let rig = TimeRig()
        rig.engine.start()
        let clock = rig.add("clock", at("09:00"))
        let other = rig.add("other", Trigger(type: "lid.closed"))
        rig.sleep(3600 + 30)                                  // 09:00:30; the one-shot has not fired yet
        var edited = other
        edited.name = "renamed"
        rig.engine.update(edited)
        await rig.h.settle()
        #expect(rig.runs == ["test.benign"])
        #expect(rig.engine.nextDue(of: clock.id) == t0.addingTimeInterval(3600 + 86400))
    }

    @Test func aTimeZoneChangeRearmsClockRulesFromTheWallClock() {
        let rig = TimeRig()
        rig.engine.start()
        let rule = rig.add(at("18:00"))
        #expect(rig.engine.nextDue(of: rule.id) == t0.addingTimeInterval(10 * 3600))   // 18:00 UTC
        rig.calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!                    // 08:00 UTC is 17:00 there
        rig.jumps.jump()
        #expect(rig.engine.nextDue(of: rule.id) == t0.addingTimeInterval(3600))         // 18:00 in Tokyo
        #expect(rig.h.scheduler.nextDelay == 3600)
    }

    @Test func dateTimeTextAndTimeConditionsFollowTheTimeZone() {
        let rig = TimeRig()
        rig.engine.start()
        let rule = Rule(name: "r", trigger: Trigger(type: "lid.closed"))
        #expect(rig.engine.templateResolver(trigger: "").resolve("{date} {time}") == "2027-01-15 08:00")
        #expect(!ConditionEvaluator.evaluate(.timeBetween(from: "16:30", to: "17:30"),
                                             in: rig.engine.conditionEnvironment(for: rule)).holds)
        rig.calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        #expect(rig.engine.templateResolver(trigger: "").resolve("{date} {time}") == "2027-01-15 17:00")
        #expect(ConditionEvaluator.evaluate(.timeBetween(from: "16:30", to: "17:30"),
                                            in: rig.engine.conditionEnvironment(for: rule)).holds)
    }

    @Test func editingOneRuleLeavesAnotherIntervalRulesNextRunAlone() async {
        let rig = TimeRig()
        rig.engine.start()
        let a = rig.add("A", every(2))
        let b = rig.add("B", every(3))
        await rig.h.advance(3600)
        #expect(rig.engine.nextDue(of: b.id) == t0.addingTimeInterval(3 * 3600))
        var edited = a
        edited.trigger.params["hours"] = .number(4)
        rig.engine.update(edited)
        #expect(rig.engine.nextDue(of: b.id) == t0.addingTimeInterval(3 * 3600))      // B's next run did not move
        #expect(rig.engine.nextDue(of: a.id) == t0.addingTimeInterval(4 * 3600))      // A keeps its start
        await rig.h.advance(2 * 3600)
        #expect(rig.engine.runLog.map(\.ruleName) == ["B"])
    }

    @Test func anIntervalRuleKeepsItsRhythmAcrossARelaunch() async {
        let rig = TimeRig()
        rig.engine.start()
        let rule = rig.add(every(2))
        await rig.h.advance(3600)
        rig.relaunch()
        #expect(rig.engine.nextDue(of: rule.id) == t0.addingTimeInterval(2 * 3600))
        await rig.h.advance(3600)
        #expect(rig.runs == ["test.benign"])
    }

    @Test func intervalRunsMissedWhileAsleepAreSkippedKeepingTheRhythm() async {
        let rig = TimeRig()
        rig.engine.start()
        let rule = rig.add(every(2))
        rig.sleep(5 * 3600)
        rig.jumps.jump()
        await rig.h.settle()
        #expect(rig.runs.isEmpty)
        #expect(rig.engine.nextDue(of: rule.id) == t0.addingTimeInterval(6 * 3600))
        await rig.h.advance(3600)
        #expect(rig.runs == ["test.benign"])
    }

    @Test func switchingAnIntervalRuleOffAndOnStartsItsRhythmAgain() async {
        let rig = TimeRig()
        rig.engine.start()
        let rule = rig.add(every(2))
        await rig.h.advance(3600)
        _ = rig.engine.setEnabled(rule.id, false)
        _ = rig.engine.setEnabled(rule.id, true)
        #expect(rig.engine.nextDue(of: rule.id) == t0.addingTimeInterval(3 * 3600))
    }
}

/// The rules file is never lost, questions die with their rule, and the log stays small.
@MainActor @Suite struct EngineStorageAndLogTests {
    @Test func aDamagedRulesFileIsCopiedAsideBeforeAnySave() throws {
        let h = Harness()
        h.addVerb("test.benign")
        let damaged = Data("{ \"schema\": \"qalm.rules/1\", \"rules\": [ broken".utf8)
        try damaged.write(to: h.store.rulesURL)
        h.engine.start()
        #expect(h.engine.rules.isEmpty)
        #expect(h.engine.lastError?.contains("damaged") == true)
        let copies = try FileManager.default.contentsOfDirectory(at: h.directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("automations-damaged-") }
        #expect(copies.count == 1)
        let copy = try #require(copies.first)
        h.addRule(trigger: lidClosed)                          // the first save after the damage
        #expect(try Data(contentsOf: copy) == damaged)
        #expect(h.store.loadRules().rules.count == 1)
    }

    @Test func theSameDamagedFileIsCopiedOnlyOnce() throws {
        let h = Harness()
        try Data("{ broken".utf8).write(to: h.store.rulesURL)
        _ = h.store.loadRules()
        _ = h.store.loadRules()                                // the next launch
        let copies = try FileManager.default.contentsOfDirectory(atPath: h.directory.path)
            .filter { $0.hasPrefix("automations-damaged-") }
        #expect(copies.count == 1)
        try Data("{ broken differently".utf8).write(to: h.store.rulesURL)
        _ = h.store.loadRules()
        #expect(try FileManager.default.contentsOfDirectory(atPath: h.directory.path)
            .filter { $0.hasPrefix("automations-damaged-") }.count == 2)
    }

    @Test func aDamagedRulesFileKeepsTheIntervalRhythmOfItsRules() throws {
        let h = Harness()
        h.settings.set(AutomationEngine.intervalAnchorsKey, ["lost-rule": 1_799_990_000])
        try Data("{ broken".utf8).write(to: h.store.rulesURL)
        h.engine.start()
        h.addVerb("test.benign")
        h.addRule(trigger: lidClosed)
        #expect(h.settings.get(AutomationEngine.intervalAnchorsKey)["lost-rule"] == 1_799_990_000)
    }

    @Test func aRulesFileThatCannotBeReadIsNeverOverwritten() throws {
        let h = Harness()
        h.addVerb("test.benign")
        let url = h.store.rulesURL
        let original = try RulesCoding.encoder().encode(RulesFile(rules: [
            Rule(name: "Kept", trigger: lidClosed, actions: [ActionSpec(verb: "test.benign")]),
        ]))
        try original.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        guard !FileManager.default.isReadableFile(atPath: url.path) else { return }   // root reads anything
        h.engine.start()
        #expect(h.engine.lastError != nil)
        h.addRule(trigger: lidClosed)
        #expect(h.engine.lastError != nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(try Data(contentsOf: url) == original)
    }

    @Test(arguments: ["delete", "switch off", "edit"])
    func changingARuleWithdrawsItsOpenQuestion(_ change: String) async throws {
        let h = Harness()
        h.addVerb("claude.ask", feature: .claude, effect: .outward)
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let rule = h.engine.add(Rule(name: "asks", trigger: lidClosed, actions: [ActionSpec(verb: "claude.ask")],
                                     limits: RuleLimits(debounceSeconds: 0, cooldownSeconds: 0, maxPerHour: 100),
                                     confirm: .askEveryTime))
        #expect(h.engine.setEnabled(rule.id, true) == .enabled)
        h.publish("lid.closed", .flag(true))
        await h.settle()
        let id = AutomationEngine.confirmNoticeID(rule.id)
        #expect(h.notices.shown.last?.id == id)
        switch change {
        case "delete": h.engine.delete(rule.id)
        case "switch off": _ = h.engine.setEnabled(rule.id, false)
        default:
            var edited = try #require(h.engine.rule(rule.id))
            edited.name = "renamed"
            h.engine.update(edited)
        }
        await h.settle()
        #expect(h.notices.dismissed.contains(id))
        #expect(h.engine.waitingRuleIDs.isEmpty)
        h.notices.click("run", in: id)                         // a late click on the old question
        await h.settle()
        #expect(h.recorder.runs.isEmpty)
    }

    @Test func aBurstOfSkipsIsOneLogLineWrittenOnce() {
        let h = Harness()
        h.addVerb("test.benign")
        h.engine.start()
        let rule = h.addRule(trigger: lidClosed)
        let start = h.clock
        for minute in 0..<3 {
            h.clock = start.addingTimeInterval(Double(minute) * 60)
            h.engine.record(rule, trigger: "closed", result: .rateLimited, detail: "limit: 1 runs an hour for this rule")
        }
        #expect(h.engine.runLog.count == 1)
        #expect(h.engine.runLog.first?.date == start.addingTimeInterval(120))
        #expect(h.store.loadLog().map(\.date) == [start])     // the repeats did not rewrite the file
        h.engine.stop()
        #expect(h.store.loadLog().map(\.date) == [start.addingTimeInterval(120)])
    }

    @Test func onlyRateLimitedAndLoopGuardedEntriesCollapse() {
        let h = Harness()
        h.addVerb("test.benign")
        h.engine.start()
        let rule = h.addRule(trigger: lidClosed)
        h.engine.record(rule, trigger: "x", result: .skipped, detail: "Missed: the Mac was asleep or the clock changed")
        h.engine.record(rule, trigger: "x", result: .skipped, detail: "Missed: the Mac was asleep or the clock changed")
        h.engine.record(rule, trigger: "x", result: .loopGuarded, detail: "ignored")
        h.engine.record(rule, trigger: "x", result: .loopGuarded, detail: "ignored")
        #expect(h.engine.runLog.map(\.result) == [.skipped, .skipped, .loopGuarded])
    }

    @Test func theLogAndExportUsePlainWords() {
        #expect(ActionOutcomeKind.rateLimited.displayName == "Too frequent")
        #expect(ActionOutcomeKind.loopGuarded.displayName == "Loop stopped")
        #expect(ActionOutcomeKind.expired.displayName == "No answer")
        #expect(AutomationsPaneText.exportedText(1) == "Exported 1 rule.")
        #expect(AutomationsPaneText.exportedText(3) == "Exported 3 rules.")
        #expect(AutomationsPaneText.deleteTitle(Rule(name: "Wrap up", trigger: lidClosed)) == "Delete \"Wrap up\"?")
        let line = RunLogLine.action(ActionLogEntry(verb: "time.startTimer", outcome: .ran, detail: "10:00"), title: "Start a timer")
        #expect(line == "Ran: Start a timer (10:00)")
    }
}
