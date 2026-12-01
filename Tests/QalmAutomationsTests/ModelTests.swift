import Foundation
import QalmCore
import Testing
@testable import QalmAutomations

@MainActor @Suite struct ModelTests {
    private func sample() -> Rule {
        Rule(id: "6F1C", name: "Desk mode", enabled: false, createdBy: .template,
             trigger: Trigger(type: "display.externalConnected"),
             conditions: [.leaf("power.source", .equal, .string("ac")), .timeBetween(from: "08:00", to: "20:00"),
                          .weekdays([2, 3]), .notRunWithin(minutes: 10)],
             actions: [ActionSpec(verb: "windows.applyLayout", params: ["layout": .text("Desk")]),
                       ActionSpec(verb: "control.setVolume", params: ["level": .number(30), "mute": .flag(false)], continueOnError: true),
                       ActionSpec(verb: "launcher.open", params: ["app": .app(bundleID: "com.apple.Safari"),
                                                                  "url": .url(URL(string: "https://example.com")!),
                                                                  "file": .file(URL(fileURLWithPath: "/tmp/x.txt")),
                                                                  "wait": .duration(seconds: 600), "mode": .choice("fast")])],
             template: "deskMode")
    }

    @Test func aRuleSurvivesAJSONRoundTrip() throws {
        let rule = sample()
        let data = try RulesCoding.encoder().encode(RulesFile(rules: [rule]))
        let back = try RulesCoding.decodeRules(data)
        #expect(back == [rule])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"schema\" : \"qalm.rules/1\""))
        #expect(text.contains("\"layout\" : {"))
    }

    @Test func theSpecExampleDecodes() throws {
        let json = """
        { "schema": "qalm.rules/1", "rules": [ {
          "id": "6F1C", "name": "Desk mode", "enabled": false, "createdBy": "template",
          "trigger": { "type": "display.externalConnected" },
          "conditions": [ { "leaf": "power.source", "op": "==", "value": "ac" } ],
          "actions": [ { "verb": "windows.applyLayout", "params": { "layout": { "text": "Desk" } } },
                       { "verb": "ambient.alert", "params": { "text": { "text": "Desk layout applied" } } } ],
          "limits": { "debounceSeconds": 2, "cooldownSeconds": 60, "maxPerHour": 12 },
          "confirm": "none", "trust": null } ] }
        """
        let rules = try RulesCoding.decodeRules(Data(json.utf8))
        #expect(rules.count == 1)
        #expect(rules[0].conditions == [.leaf("power.source", .equal, .string("ac"))])
        #expect(rules[0].actions.map(\.verb) == ["windows.applyLayout", "ambient.alert"])
        #expect(rules[0].trust == nil)
        #expect(rules[0].limits == RuleLimits())
    }

    @Test func plainScalarParametersAsInTheSpecSketchAreAccepted() throws {
        let json = #"{"schema":"qalm.rules/1","rules":[{"id":"1","name":"n","enabled":false,"createdBy":"editor","trigger":{"type":"vpn.up"},"conditions":[],"actions":[{"verb":"windows.applyLayout","params":{"layout":"Desk","n":3,"on":true}}],"limits":{"debounceSeconds":2,"cooldownSeconds":60,"maxPerHour":12},"confirm":"none","trust":null}]}"#
        let rule = try RulesCoding.decodeRules(Data(json.utf8))[0]
        #expect(rule.actions[0].params == ["layout": .text("Desk"), "n": .number(3), "on": .flag(true)])
    }

    @Test func aWrongOrMissingSchemaIsRefusedWithAReadableError() {
        #expect(throws: RulesFileError.wrongSchema("avionics.rules/9")) {
            try RulesCoding.decodeRules(Data(#"{"schema":"avionics.rules/9","rules":[]}"#.utf8))
        }
        #expect(throws: RulesFileError.self) { try RulesCoding.decodeRules(Data("nonsense".utf8)) }
    }

    @Test func trustHashCoversWhatTheRuleDoesAndNotItsName() {
        let rule = sample()
        var renamed = rule
        renamed.name = "Another name"
        renamed.enabled = true
        #expect(rule.trustHash(scriptDigests: []) == renamed.trustHash(scriptDigests: []))
        var edited = rule
        edited.actions[0].params["layout"] = .text("Other")
        #expect(rule.trustHash(scriptDigests: []) != edited.trustHash(scriptDigests: []))
        var retimed = rule
        retimed.limits.cooldownSeconds = 5
        #expect(rule.trustHash(scriptDigests: []) != retimed.trustHash(scriptDigests: []))
        #expect(rule.trustHash(scriptDigests: ["a"]) != rule.trustHash(scriptDigests: ["b"]))
    }

    @Test func conditionsCompareLeavesTimeAndWeekdays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let monday9 = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 9, minute: 30)))
        let values: [MetricID: MetricValue] = ["battery.percent": .number(50), "power.source": .text("AC"),
                                               "system.runningApps": .text("Finder\nXcode"), "audio.input.inUse": .flag(true)]
        let env = ConditionEnvironment(value: { values[$0] }, now: monday9, lastRun: monday9.addingTimeInterval(-300), calendar: calendar)
        func holds(_ c: Condition) -> Bool { ConditionEvaluator.evaluate(c, in: env).holds }
        #expect(holds(.leaf("battery.percent", .greater, .number(40))))
        #expect(!holds(.leaf("battery.percent", .less, .number(40))))
        #expect(holds(.leaf("power.source", .equal, .string("ac"))))
        #expect(holds(.leaf("system.runningApps", .contains, .string("xcode"))))
        #expect(holds(.leaf("audio.input.inUse", .equal, .bool(true))))
        #expect(!holds(.leaf("wifi.ssid", .equal, .string("Home"))))     // no value: does not hold
        #expect(holds(.timeBetween(from: "09:00", to: "17:00")))
        #expect(!holds(.timeBetween(from: "10:00", to: "17:00")))
        #expect(holds(.timeBetween(from: "22:00", to: "10:00")))           // crosses midnight
        #expect(holds(.weekdays([2])))
        #expect(!holds(.weekdays([1, 7])))
        #expect(!holds(.notRunWithin(minutes: 10)))                         // ran 5 minutes ago
        #expect(holds(.notRunWithin(minutes: 5)))
    }

    @Test func templatesFillLeavesWithUnitsAndLeaveUnknownNamesVisible() {
        let resolver = TemplateResolver(triggerValue: "19%", leafText: { $0.rawValue == "battery.percent" ? "19%" : nil },
                                        now: Date(timeIntervalSince1970: 0), calendar: Calendar(identifier: .gregorian))
        #expect(resolver.resolve("Battery {battery.percent}, trigger {trigger.value}") == "Battery 19%, trigger 19%")
        #expect(resolver.resolve("{wifi.ssid} and {unfinished") == "{wifi.ssid} and {unfinished")
        #expect(resolver.resolve(["a": .text("{battery.percent}"), "b": .number(1)]) == ["a": .text("19%"), "b": .number(1)])
    }

    // MARK: Store

    @Test func theRunLogKeepsTwoHundredRunsAndTruncatesDetail() throws {
        let harness = Harness()
        var runs: [RunLogEntry] = []
        for n in 0..<250 {
            runs.append(RunLogEntry(date: Date(timeIntervalSince1970: Double(n)), ruleID: "r", ruleName: "R", trigger: "x",
                                    result: .failed, actions: [ActionLogEntry(verb: "v", outcome: .failed, detail: String(repeating: "e", count: 900))]))
        }
        #expect(harness.store.saveLog(runs) == nil)
        let loaded = harness.store.loadLog()
        #expect(loaded.count == 200)
        #expect(loaded.first?.date == Date(timeIntervalSince1970: 50))      // the oldest were dropped
        #expect(loaded[0].actions[0].detail?.count == 500)
    }

    @Test func aMissingFolderIsCreatedOwnerOnly() throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-rules-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: parent) }
        let store = RuleStore(directory: parent.appendingPathComponent("qalm", isDirectory: true))
        #expect(store.saveRules([]) == nil)
        #expect(store.loadRules().error == nil)
        let attributes = try FileManager.default.attributesOfItem(atPath: parent.appendingPathComponent("qalm").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }

    @Test func aFolderThatCannotBeCreatedIsReported() {
        let store = RuleStore(directory: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
        #expect(store.saveRules([]) != nil)
        #expect(store.loadRules().rules.isEmpty)
    }

    @Test func anUnreadableRulesFileIsReportedAndLeftAlone() throws {
        let harness = Harness()
        try Data("{ not json".utf8).write(to: harness.store.rulesURL)
        let loaded = harness.store.loadRules()
        #expect(loaded.rules.isEmpty)
        #expect(loaded.error != nil)
        #expect(try Data(contentsOf: harness.store.rulesURL) == Data("{ not json".utf8))
    }
}
