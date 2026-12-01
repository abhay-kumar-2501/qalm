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

    @Test func aTimedRuleFiresAtItsTimeAndRearms() async {
        let h = Harness()
        h.addVerb("test.benign")
        h.engine.start()
        let calendar = Calendar.current
        let target = h.clock.addingTimeInterval(3600)
        let c = calendar.dateComponents([.hour, .minute], from: target)
        let time = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        let rule = h.addRule(trigger: Trigger(type: "time.at", params: ["time": .string(time)]))
        let delay = h.scheduler.nextDelay ?? 0
        #expect(delay > 0 && delay <= 3700)
        await h.advance(delay - 1)
        #expect(h.recorder.runs.isEmpty)
        await h.advance(2)
        #expect(h.recorder.runs == ["test.benign"])
        #expect(h.scheduler.pendingCount == 1)             // the next day
        #expect(h.engine.rule(rule.id)?.enabled == true)
    }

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
