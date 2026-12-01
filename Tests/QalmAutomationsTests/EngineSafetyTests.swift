import Foundation
import QalmCore
import Testing
@testable import QalmAutomations

private let lidClosed = Trigger(type: "lid.closed")
/// 19 % as HUDFormat prints it (the space before the unit is not an ordinary one).
private let pct19 = HUDFormat.value(19, unit: .percent)
private let fast = RuleLimits(debounceSeconds: 0, cooldownSeconds: 0, maxPerHour: 100)

/// Trust, "ask every time", Test run, Run now, Autopilot, templates, import and export.
@MainActor @Suite struct EngineSafetyTests {
    private func rule(_ h: Harness, verb: String, params: [String: VerbValue] = [:], confirm: ConfirmMode = .none) -> Rule {
        h.engine.add(Rule(name: "R", trigger: lidClosed, actions: [ActionSpec(verb: verb, params: params)], limits: fast, confirm: confirm))
    }

    // MARK: Trust

    @Test func destructiveAndOutwardRulesCannotBeEnabledWithoutTrust() {
        let h = Harness()
        h.addVerb("clipboard.clearHistory", feature: .clipboard, effect: .destructive)
        h.addVerb("claude.ask", feature: .claude, effect: .outward, parameters: [VerbParameter(name: "prompt", title: "Prompt", kind: .text)])
        h.engine.start()
        let clear = rule(h, verb: "clipboard.clearHistory")
        let ask = rule(h, verb: "claude.ask", params: ["prompt": .text("Summarise {battery.percent}")])
        #expect(h.engine.requiresTrust(clear))
        #expect(h.engine.setEnabled(clear.id, true) == .needsTrust)
        #expect(h.engine.setEnabled(ask.id, true) == .needsTrust)
        #expect(h.engine.rules.allSatisfy { !$0.enabled })
        #expect(h.engine.trust(clear.id) == .enabled)
        #expect(h.engine.rule(clear.id)?.enabled == true)
        #expect(h.engine.isTrusted(h.engine.rule(clear.id)!))
    }

    @Test func benignRulesNeedNoTrust() {
        let h = Harness()
        h.addVerb("test.benign")
        h.engine.start()
        let r = rule(h, verb: "test.benign")
        #expect(!h.engine.requiresTrust(r))
        #expect(h.engine.setEnabled(r.id, true) == .enabled)
    }

    @Test func aDangerousScriptIsClassedByItsParametersAndNeedsTrust() {
        let h = Harness()
        registerScriptVerb(h)
        h.engine.start()
        let safe = rule(h, verb: "launcher.runScript", params: ["danger": .flag(false), "script": .text("s")])
        let risky = rule(h, verb: "launcher.runScript", params: ["danger": .flag(true), "script": .text("s")])
        #expect(h.engine.setEnabled(safe.id, true) == .enabled)
        #expect(h.engine.setEnabled(risky.id, true) == .needsTrust)
    }

    @Test func editingATrustedRuleWithdrawsTrustAndSwitchesItOff() {
        let h = Harness()
        h.addVerb("claude.ask", feature: .claude, effect: .outward, parameters: [VerbParameter(name: "prompt", title: "Prompt", kind: .text)])
        h.engine.start()
        let r = rule(h, verb: "claude.ask", params: ["prompt": .text("a")])
        #expect(h.engine.trust(r.id) == .enabled)
        var edited = h.engine.rule(r.id)!
        edited.actions[0].params["prompt"] = .text("b")
        h.engine.update(edited)
        let after = h.engine.rule(r.id)!
        #expect(after.trust == nil)
        #expect(!after.enabled)
        #expect(h.engine.setEnabled(r.id, true) == .needsTrust)
        // Renaming does not matter.
        #expect(h.engine.trust(r.id) == .enabled)
        var renamed = h.engine.rule(r.id)!
        renamed.name = "Another name"
        h.engine.update(renamed)
        #expect(h.engine.rule(r.id)?.enabled == true)
        #expect(h.engine.rule(r.id)?.trust != nil)
    }

    @Test func aChangedScriptFileWithdrawsTrustAndTheRuleDoesNotRun() async {
        let h = Harness()
        h.useScriptState()
        registerScriptVerb(h)
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let r = rule(h, verb: "launcher.runScript", params: ["danger": .flag(true), "script": .text("s")])
        #expect(h.engine.trust(r.id) == .enabled)
        h.script.digest = "v2"                               // the file changed on disk
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs.isEmpty)
        #expect(h.engine.runLog.last?.result == .skipped)
        #expect(h.engine.rule(r.id)?.enabled == false)
        #expect(h.engine.rule(r.id)?.trust == nil || !h.engine.isTrusted(h.engine.rule(r.id)!))
    }

    @Test func aTrustedRuleRunsWithoutAsking() async {
        let h = Harness()
        h.addVerb("claude.ask", feature: .claude, effect: .outward)
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let r = rule(h, verb: "claude.ask")
        _ = h.engine.trust(r.id)
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs == ["claude.ask"])
        #expect(h.recorder.calls[0].initiator == .automation(ruleID: r.id))
        #expect(h.notices.shown.isEmpty)
        #expect(h.confirm.requests.isEmpty)
    }

    @Test func importedRulesWithTrustNeverKeepIt() throws {
        let h = Harness()
        h.addVerb("claude.ask", feature: .claude, effect: .outward)
        h.engine.start()
        let r = rule(h, verb: "claude.ask")
        _ = h.engine.trust(r.id)
        // Export drops trust; even a hand-edited file with trust cannot bring it in.
        var forged = h.engine.rule(r.id)!
        forged.enabled = true
        let data = try RulesCoding.encoder().encode(RulesFile(rules: [forged]))
        let imported = try h.engine.importRules(data)
        #expect(imported.count == 1)
        #expect(imported[0].trust == nil)
        #expect(!imported[0].enabled)
        #expect(imported[0].createdBy == .imported)
        #expect(imported[0].id != r.id)
    }

    // MARK: Ask every time

    @Test func askEveryTimeRaisesANoticeAndRunsOnlyOnRun() async {
        let h = Harness()
        h.addVerb("claude.ask", feature: .claude, effect: .outward)
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let r = rule(h, verb: "claude.ask")
        #expect(h.engine.chooseAskEveryTime(r.id) == .enabled)
        let id = "automation.confirm.\(r.id)"

        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs.isEmpty)
        #expect(h.notices.shown.last?.id == id)
        #expect(h.notices.shown.last?.actions.map(\.title) == ["Run", "Skip"])
        #expect(h.engine.status(of: h.engine.rule(r.id)!) == .waiting)
        h.notices.click("run", in: id)
        await h.settle()
        #expect(h.recorder.runs == ["claude.ask"])

        h.publish("lid.closed", .flag(false))
        h.publish("lid.closed", .flag(true))
        await h.settle()
        h.notices.click("skip", in: id)
        await h.settle()
        #expect(h.recorder.runs.count == 1)
        #expect(h.engine.runLog.last?.result == .declined)
    }

    @Test func anUnansweredQuestionExpiresAfterFiveMinutesAndNothingRuns() async {
        let h = Harness()
        h.addVerb("claude.ask", feature: .claude, effect: .outward)
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let r = rule(h, verb: "claude.ask")
        _ = h.engine.chooseAskEveryTime(r.id)
        h.publish("lid.closed", .flag(true))
        await h.settle()
        await h.advance(299)
        #expect(h.engine.runLog.isEmpty)
        await h.advance(2)
        #expect(h.recorder.runs.isEmpty)
        #expect(h.engine.runLog.last?.result == .expired)
        #expect(h.notices.dismissed.contains("automation.confirm.\(r.id)"))
        // The slot was given back: the next edge is not rate-limited.
        h.publish("lid.closed", .flag(false))
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.notices.shown.count == 2)
    }

    // MARK: Test run and Run now

    @Test func testRunChangesNothingAndItsDescriptionsMatchWhatRunNowDoes() async {
        let h = Harness()
        let recorder = h.recorder
        h.registry.register(Verb(
            id: "control.say", title: "Say", feature: .control,
            parameters: [VerbParameter(name: "text", title: "Text", kind: .text)], effect: .benign,
            describe: { params in "Would say \(params["text"]?.text ?? "")" },
            run: { params, ctx in
                recorder.calls.append(RecordedCall(verb: "control.say", params: params, initiator: ctx.initiator))
                return .done("Said \(params["text"]?.text ?? "")")
            }))
        h.publish("battery.percent", .number(19))
        h.publish("power.source", .text("battery"))
        h.engine.start()
        let r = h.engine.add(Rule(name: "Say", trigger: Trigger(type: "battery.below", params: ["percent": .number(20)]),
                                  conditions: [.leaf("power.source", .equal, .string("battery")), .leaf("battery.percent", .greater, .number(50))],
                                  actions: [ActionSpec(verb: "control.say", params: ["text": .text("Battery {battery.percent} at {trigger.value}")])]))
        let report = await h.engine.testRun(r)
        #expect(recorder.calls.isEmpty)                                    // nothing ran
        #expect(h.engine.runLog.isEmpty)                                   // nothing logged
        #expect(report.conditions.map(\.holds) == [true, false])
        #expect(!report.conditionsHold)
        #expect(report.conditions[1].detail.contains("battery.percent is"))
        #expect(report.actions.map(\.description) == ["Would say Battery \(pct19) at \(pct19)"])

        await h.engine.runNow(r.id)
        #expect(recorder.calls.map(\.params) == [["text": .text("Battery \(pct19) at \(pct19)")]])
        let said = h.engine.runLog.last?.actions.first?.detail
        #expect(said == "Said Battery \(pct19) at \(pct19)")
        #expect(report.actions[0].description.dropFirst("Would say ".count) == said?.dropFirst("Said ".count) ?? "")
        #expect(h.engine.runLog.last?.trigger == "manual")
    }

    @Test func testRunReportsUnavailableVerbsAndBadParameters() async {
        let h = Harness()
        h.addVerb("test.vol", parameters: [VerbParameter(name: "level", title: "Level", kind: .number(0...100))])
        h.engine.start()
        let r = h.engine.add(Rule(name: "x", trigger: lidClosed, actions: [
            ActionSpec(verb: "test.vol", params: ["level": .number(900)]), ActionSpec(verb: "gone.verb")]))
        let report = await h.engine.testRun(r)
        #expect(report.actions[0].problems.count == 1)
        #expect(report.actions[0].description.hasPrefix("Cannot run"))
        #expect(report.actions[1].description.contains("feature is off"))
    }

    @Test func runNowAsksBeforeAnUntrustedOutwardRule() async {
        let h = Harness()
        h.addVerb("claude.ask", feature: .claude, effect: .outward)
        h.engine.start()
        let r = rule(h, verb: "claude.ask")
        h.confirm.answer = false
        await h.engine.runNow(r.id)
        #expect(h.confirm.requests.count == 1)
        #expect(h.confirm.requests[0].style == .outward)
        #expect(h.confirm.requests[0].detail?.contains("claude.ask") == true)
        #expect(h.recorder.runs.isEmpty)
        #expect(h.engine.runLog.last?.result == .declined)
        h.confirm.answer = true
        await h.engine.runNow(r.id)
        #expect(h.recorder.runs == ["claude.ask"])
    }

    @Test func theTrustSheetShowsEverythingTheRuleDoes() async {
        let h = Harness()
        h.useScriptState()
        registerScriptVerb(h)
        h.publish("battery.percent", .number(19))
        h.engine.start()
        let r = h.engine.add(Rule(name: "Script", trigger: Trigger(type: "battery.below", params: ["percent": .number(20)]),
                                  conditions: [.leaf("power.source", .equal, .string("battery"))],
                                  actions: [ActionSpec(verb: "launcher.runScript",
                                                       params: ["danger": .flag(true), "script": .text("s"),
                                                                "note": .text("level {battery.percent}")])]))
        let sheet = await h.engine.trustSheet(for: r)
        #expect(sheet.trigger == "Battery below 20%")
        #expect(sheet.conditions == ["power.source is battery"])
        #expect(sheet.actions[0].effect == .destructive)
        #expect(sheet.actions[0].parameters.contains("note: level {battery.percent}  =>  level \(pct19)"))
        #expect(sheet.scripts == [.init(path: "/tmp/s.sh", firstLines: "echo hi")])
        #expect(sheet.plainText.contains("SCRIPT /tmp/s.sh"))
    }

    // MARK: Autopilot

    private func addAutopilotVerb(_ h: Harness) {
        h.addVerb("autopilot.runSaved", feature: .autopilot, effect: .outward,
                  parameters: [VerbParameter(name: "task", title: "Task", kind: .text)])
    }

    @Test func runAutopilotTaskGoesThroughTheVerbAndNeedsTrust() async {
        let h = Harness()
        addAutopilotVerb(h)
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let r = rule(h, verb: "autopilot.runSaved", params: ["task": .text("Tidy the Downloads folder")])
        #expect(h.engine.availableActions().contains { $0.id == "autopilot.runSaved" && $0.effect == .outward })
        #expect(h.engine.setEnabled(r.id, true) == .needsTrust)
        #expect(h.engine.trust(r.id) == .enabled)
        h.publish("lid.closed", .flag(true))
        await h.settle()
        // The registered verb ran, with the rule as the initiator. The engine itself neither
        // submits to Autopilot nor approves a plan: the plan card is Autopilot's to show.
        #expect(h.recorder.calls.map(\.verb) == ["autopilot.runSaved"])
        #expect(h.recorder.calls[0].params["task"] == .text("Tidy the Downloads folder"))
        #expect(h.autopilot.submitted.isEmpty)
        #expect(h.autopilot.approved.isEmpty)
        #expect(h.engine.runLog.last?.result == .ran)
        let report = await h.engine.testRun(h.engine.rule(r.id)!)
        #expect(report.actions[0].description.contains("autopilot.runSaved"))
        #expect(h.recorder.calls.count == 1)                               // Test run ran nothing
    }

    @Test func withAutopilotOffTheActionIsUnavailableAndTheRuleCannotBeEnabled() {
        let h = Harness()
        h.engine.start()
        let r = rule(h, verb: "autopilot.runSaved", params: ["task": .text("Tidy")])
        #expect(!h.engine.availableActions().contains { $0.id == "autopilot.runSaved" })
        guard case .needsSetup(let problems) = h.engine.setEnabled(r.id, true) else {
            Issue.record("expected needsSetup")
            return
        }
        #expect(problems.contains { $0.contains("autopilot.runSaved is not available") })
        #expect(h.autopilot.approved.isEmpty)
    }

    // MARK: Templates

    @Test func sevenToEightTemplatesShipDisabledAndUntrusted() {
        #expect(RuleTemplates.all.count == 8)
        for template in RuleTemplates.all {
            let rule = template.makeRule()
            #expect(!rule.enabled)
            #expect(rule.trust == nil)
            #expect(rule.createdBy == .template)
            #expect(rule.template == template.id)
            #expect(TriggerCatalog.kind(rule.trigger.type) != nil, Comment(rawValue: template.title))
            #expect(!rule.actions.isEmpty)
        }
        #expect(Set(RuleTemplates.all.map(\.id)).count == 8)
    }

    @Test func aTemplateAsksForItsMissingPiecesWhenSwitchedOn() {
        let h = Harness()
        h.registry.register(Verb(id: "windows.applyLayout", title: "Apply layout", feature: .windows,
                                 parameters: [VerbParameter(name: "name", title: "Layout name", kind: .text)], effect: .benign,
                                 describe: { _ in "" }, run: { _, _ in .done(nil) }))
        h.engine.start()
        let rule = h.engine.addTemplate(RuleTemplates.template("deskMode")!)
        guard case .needsSetup(let problems) = h.engine.setEnabled(rule.id, true) else {
            Issue.record("expected needsSetup")
            return
        }
        #expect(problems.contains { $0.contains("Layout name is needed") })
        var filled = h.engine.rule(rule.id)!
        filled.actions[0].params["name"] = .text("Desk")
        h.engine.update(filled)
        #expect(h.engine.setEnabled(rule.id, true) == .enabled)
    }

    @Test func theWiFiTemplateNeedsLocationAndAsksForIt() {
        let h = Harness()
        h.addVerb("launcher.openApp", feature: .launcher, parameters: [VerbParameter(name: "app", title: "App name", kind: .text)])
        h.permissions.statuses[.location] = .notDetermined
        h.engine.start()
        let rule = h.engine.addTemplate(RuleTemplates.template("homeWiFi")!)
        var filled = rule
        filled.trigger.params["ssid"] = .string("Home")
        filled.actions[0].params["app"] = .text("Safari")
        h.engine.update(filled)
        guard case .needsSetup(let problems) = h.engine.setEnabled(rule.id, true) else {
            Issue.record("expected needsSetup")
            return
        }
        #expect(problems.contains { $0.contains("Location") })
        #expect(h.permissions.requested == [.location])
        h.permissions.statuses[.location] = .granted
        #expect(h.engine.setEnabled(rule.id, true) == .enabled)
        h.permissions.statuses[.location] = .denied
        #expect(h.engine.status(of: h.engine.rule(rule.id)!) == .needsPermission("Location"))
    }

    @Test func theWrapUpTemplateRunsFromAClockTimer() async {
        let h = Harness()
        h.addVerb("ambient.alert", feature: .island, parameters: [VerbParameter(name: "text", title: "Text", kind: .text)])
        h.addVerb("time.startTimer", feature: .time, parameters: [VerbParameter(name: "duration", title: "Duration", kind: .duration)])
        h.engine.start()
        let rule = h.engine.addTemplate(RuleTemplates.template("wrapUp")!)
        #expect(h.engine.setEnabled(rule.id, true) == .enabled)
        #expect(h.scheduler.pendingCount == 1)
        await h.advance((h.scheduler.nextDelay ?? 0) + 1)
        #expect(h.recorder.calls.map(\.verb) == ["ambient.alert", "time.startTimer"])
        #expect(h.recorder.calls[1].params["duration"] == .duration(seconds: 600))
    }

    // MARK: Import and export

    @Test func exportThenImportReproducesTheRulesDisabledAndUntrusted() throws {
        let h = Harness()
        h.addVerb("test.benign")
        h.addVerb("claude.ask", feature: .claude, effect: .outward)
        h.engine.start()
        let a = h.addRule("Benign", trigger: Trigger(type: "battery.below", params: ["percent": .number(15)]),
                          conditions: [.weekdays([2, 3])])
        let b = rule(h, verb: "claude.ask")
        _ = h.engine.trust(b.id)
        #expect(h.engine.rule(a.id)?.enabled == true && h.engine.rule(b.id)?.enabled == true)
        let data = try h.engine.exportData()

        let other = Harness()
        other.engine.start()
        let imported = try other.engine.importRules(data)
        #expect(imported.count == 2)
        #expect(other.engine.rules.allSatisfy { !$0.enabled && $0.trust == nil && $0.createdBy == .imported })
        for (original, copy) in zip([h.engine.rule(a.id)!, h.engine.rule(b.id)!], other.engine.rules) {
            #expect(original.name == copy.name)
            #expect(original.trigger == copy.trigger)
            #expect(original.conditions == copy.conditions)
            #expect(original.actions == copy.actions)
            #expect(original.limits == copy.limits)
        }
        #expect(other.hub.activeSubscriptions.isEmpty)                       // nothing armed by an import
        #expect(throws: RulesFileError.self) { try other.engine.importRules(Data("{}".utf8)) }
    }

    @Test func engineSourcesAreExercisedOnlyThroughVerbs() async {
        // Every action in these runs reaches the world only through the registry: the recorder
        // sees each call with the automation initiator.
        let h = Harness()
        h.addVerb("test.benign")
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let r = h.addRule(trigger: lidClosed, actions: [ActionSpec(verb: "test.benign"), ActionSpec(verb: "test.benign")])
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.calls.allSatisfy { $0.initiator == .automation(ruleID: r.id) })
        #expect(h.recorder.calls.count == 2)
    }

    @Test func aRuleIsTrustedAgainstTheFileItsScriptNameResolvesTo() async throws {
        let h = Harness()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-scripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("cleanup.sh")
        try "#!/bin/sh\necho one\n".write(to: script, atomically: true, encoding: .utf8)
        registerScriptVerb(h, files: ["Cleanup": script])
        h.useLiveScriptInspector()
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let r = rule(h, verb: "launcher.runScript", params: ["script": .text("Cleanup"), "danger": .flag(true)])
        let first = h.engine.scriptDigests(of: r)
        #expect(first.count == 1 && first[0] != "unresolved" && first[0] != "missing")
        #expect(h.engine.trust(r.id) == .enabled)
        #expect(h.engine.isTrusted(h.engine.rule(r.id)!))

        try "#!/bin/sh\nrm -rf ~\n".write(to: script, atomically: true, encoding: .utf8)
        #expect(h.engine.scriptDigests(of: r) != first)
        #expect(!h.engine.isTrusted(h.engine.rule(r.id)!))
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs.isEmpty)
        #expect(h.engine.rule(r.id)?.enabled == false)
    }

    @Test func aScriptNameThatResolvesToNothingDigestsAsUnresolved() {
        let h = Harness()
        registerScriptVerb(h, files: [:])
        h.engine.start()
        let r = rule(h, verb: "launcher.runScript", params: ["script": .text("nope")])
        #expect(h.engine.scriptDigests(of: r) == ["unresolved"])
    }

    @Test func aTrustedScriptRuleSurvivesTheLauncherBeingOff() async throws {
        let h = Harness()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-scripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("cleanup.sh")
        try "#!/bin/sh\necho one\n".write(to: script, atomically: true, encoding: .utf8)
        registerScriptVerb(h, files: ["Cleanup": script])
        h.useLiveScriptInspector()
        h.publish("lid.closed", .flag(false))
        h.engine.start()
        let r = rule(h, verb: "launcher.runScript", params: ["script": .text("Cleanup"), "danger": .flag(true)])
        #expect(h.engine.trust(r.id) == .enabled)

        // Quit and relaunch with the Launcher off: trust and the enabled flag stay.
        h.engine.stop()
        h.context.scriptResolver = nil
        h.engine.start()
        let stored = try #require(h.engine.rule(r.id))
        #expect(stored.enabled && stored.trust != nil)
        #expect(h.engine.trustVerdict(stored) == .unverifiable)
        #expect(h.engine.status(of: stored) == .unavailable("its script cannot be found"))
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs.isEmpty)
        #expect(h.engine.runLog.last?.result == .skipped && h.engine.runLog.last?.actions.first?.detail?.contains("cannot run now") == true)
        #expect(h.engine.rule(r.id)?.enabled == true && h.engine.rule(r.id)?.trust != nil)
        // Saving the rule unchanged keeps trust as well.
        h.engine.update(try #require(h.engine.rule(r.id)))
        #expect(h.engine.rule(r.id)?.trust != nil && h.engine.rule(r.id)?.enabled == true)

        // The Launcher comes back: the same file is trusted again and the rule runs.
        h.context.scriptResolver = FakeScriptResolver(files: ["Cleanup": script])
        #expect(h.engine.isTrusted(try #require(h.engine.rule(r.id))))
        h.publish("lid.closed", .flag(false))
        h.publish("lid.closed", .flag(true))
        await h.settle()
        #expect(h.recorder.runs.count == 1)
    }

    @Test func aChangedScriptStillWithdrawsTrustAtStart() async throws {
        let h = Harness()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-scripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("cleanup.sh")
        try "#!/bin/sh\necho one\n".write(to: script, atomically: true, encoding: .utf8)
        registerScriptVerb(h, files: ["Cleanup": script])
        h.useLiveScriptInspector()
        h.engine.start()
        let r = rule(h, verb: "launcher.runScript", params: ["script": .text("Cleanup"), "danger": .flag(true)])
        #expect(h.engine.trust(r.id) == .enabled)
        h.engine.stop()
        try "#!/bin/sh\nrm -rf ~\n".write(to: script, atomically: true, encoding: .utf8)
        h.engine.start()
        #expect(h.engine.rule(r.id)?.enabled == false)
    }

    @Test func scriptDigestsAreCachedUntilTheFileChanges() throws {
        let h = Harness()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-scripts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("cleanup.sh")
        try "#!/bin/sh\necho one\n".write(to: script, atomically: true, encoding: .utf8)
        let calls = Counter()
        h.useScriptInspector(ScriptInspector(digest: { _ in calls.bump(); return "d\(calls.value)" }, firstLines: { _ in nil }))
        registerScriptVerb(h, files: ["Cleanup": script])
        h.engine.start()
        let r = rule(h, verb: "launcher.runScript", params: ["script": .text("Cleanup")])
        let first = h.engine.scriptDigests(of: r)
        for _ in 0..<5 { _ = h.engine.scriptDigests(of: r) }
        #expect(calls.value == 1)
        try "#!/bin/sh\necho changed, longer\n".write(to: script, atomically: true, encoding: .utf8)
        #expect(h.engine.scriptDigests(of: r) != first)
        #expect(calls.value == 2)
    }

    // MARK: Helpers

    private func registerScriptVerb(_ h: Harness, files: [String: URL] = ["s": URL(fileURLWithPath: "/tmp/s.sh")]) {
        let recorder = h.recorder
        h.context.scriptResolver = FakeScriptResolver(files: files)
        h.registry.register(Verb(
            id: "launcher.runScript", title: "Run script", feature: .launcher,
            parameters: [VerbParameter(name: "danger", title: "Dangerous", kind: .flag, isRequired: false),
                         VerbParameter(name: "script", title: "Script", kind: .text),
                         VerbParameter(name: "note", title: "Note", kind: .text, isRequired: false)],
            effect: { params in params["danger"]?.flag == true ? .destructive : .benign },
            describe: { _ in "Would run the script" },
            run: { params, ctx in
                recorder.calls.append(RecordedCall(verb: "launcher.runScript", params: params, initiator: ctx.initiator))
                return .done(nil)
            }))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func bump() { lock.withLock { count += 1 } }
}

@MainActor private final class FakeScriptResolver: ScriptResolving {
    let files: [String: URL]
    init(files: [String: URL]) { self.files = files }
    func scriptFileURL(named name: String) -> URL? { files[name] }
}
