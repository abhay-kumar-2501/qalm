import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmClaude

// MARK: - The one key (spec 2.5)

@MainActor struct StubReader: FocusedElementReading {
    var snapshot: FocusedElementSnapshot
    func readFocusedElement() -> FocusedElementSnapshot { snapshot }
}

@MainActor @Suite struct SelectionProbeTests {
    private func classify(_ snapshot: FocusedElementSnapshot) -> SelectionDetection {
        SelectionProbe.classify(StubReader(snapshot: snapshot))
    }

    @Test func noPermissionOpensChat() {
        #expect(classify(.noPermission) == .chat(.noPermission))
    }

    @Test func aTimeoutOrErrorOpensChat() {
        #expect(classify(.unavailable) == .chat(.unavailable))
    }

    @Test func aSecureFieldOpensChatWithoutReadingAnything() {
        #expect(classify(.element(subrole: "AXSecureTextField", selectedText: nil)) == .chat(.secureField))
        // Even if some app handed back text for a secure field, it is never used.
        #expect(classify(.element(subrole: "AXSecureTextField", selectedText: "hunter2")) == .chat(.secureField))
    }

    @Test func anEmptyStringOpensChat() {
        #expect(classify(.element(subrole: nil, selectedText: "")) == .chat(.noSelection))
    }

    @Test func whitespaceAndNewlinesOnlyOpenChat() {
        #expect(classify(.element(subrole: "AXTextField", selectedText: " \n\t  \r\n")) == .chat(.noSelection))
    }

    @Test func anUnreadableSelectionOpensChat() {
        #expect(classify(.element(subrole: nil, selectedText: nil)) == .chat(.noSelection))
    }

    @Test func textOpensThePopoverWithTheTextAsSelected() {
        #expect(classify(.element(subrole: nil, selectedText: "Hello")) == .selection("Hello"))
        // Not trimmed: the text is passed on as the app reported it.
        #expect(classify(.element(subrole: "AXTextArea", selectedText: "  two words\n")) == .selection("  two words\n"))
    }

    @Test func theChipIsOfferedExceptAfterASecureField() {
        #expect(ChatReason.noSelection.offersSelectionChip)
        #expect(ChatReason.unavailable.offersSelectionChip)
        #expect(ChatReason.noPermission.offersSelectionChip)
        #expect(!ChatReason.secureField.offersSelectionChip)
    }

    @Test func theBudgetIsOneHundredFiftyMilliseconds() {
        #expect(SelectionProbe.budget == 0.15)
    }
}

@Suite struct QuotedBlockTests {
    @Test func everyLineIsQuotedAndTypingContinuesBelow() {
        #expect(QuotedBlock.make("one\ntwo") == "> one\n> two\n\n")
        #expect(QuotedBlock.make("a\n\nb") == "> a\n>\n> b\n\n")
        #expect(QuotedBlock.make("x\r\ny") == "> x\n> y\n\n")
    }
}

@MainActor @Suite struct ChatChipTests {
    private func makeModel(_ env: TestEnvironment, scheduler: ManualScheduler) -> ChatModel {
        let (client, _) = makeClient([])
        return ChatModel(engine: ChatEngine(client: client, toolBox: nil), context: env.context, model: .opus, scheduler: scheduler)
    }

    @Test func theChipShowsForFiveSecondsThenHides() {
        let env = TestEnvironment()
        let scheduler = ManualScheduler()
        let model = makeModel(env, scheduler: scheduler)
        #expect(!model.showsSelectionChip)
        model.offerSelectionChip()
        #expect(model.showsSelectionChip)
        scheduler.advance(by: 4.9)
        #expect(model.showsSelectionChip)
        scheduler.advance(by: 0.2)
        #expect(!model.showsSelectionChip)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func offeringAgainRestartsTheClock() {
        let env = TestEnvironment()
        let scheduler = ManualScheduler()
        let model = makeModel(env, scheduler: scheduler)
        model.offerSelectionChip()
        scheduler.advance(by: 4)
        model.offerSelectionChip()
        scheduler.advance(by: 4)
        #expect(model.showsSelectionChip)
        scheduler.advance(by: 1.1)
        #expect(!model.showsSelectionChip)
    }

    @Test func clickingTheChipRunsTheExplicitPathAndHidesIt() {
        let env = TestEnvironment()
        let scheduler = ManualScheduler()
        let model = makeModel(env, scheduler: scheduler)
        var ran = 0
        model.onUseSelection = { ran += 1 }
        model.offerSelectionChip()
        model.useSelection()
        #expect(ran == 1)
        #expect(!model.showsSelectionChip)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func aNewChatHidesTheChip() {
        let env = TestEnvironment()
        let scheduler = ManualScheduler()
        let model = makeModel(env, scheduler: scheduler)
        model.offerSelectionChip()
        model.newChat()
        #expect(!model.showsSelectionChip)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func openInChatPutsAQuotedBlockAtTheStartOfTheInput() {
        let env = TestEnvironment()
        let model = makeModel(env, scheduler: ManualScheduler())
        model.insertQuotedSelection("line one\nline two")
        #expect(model.input == "> line one\n> line two\n\n")
        #expect(model.entries.isEmpty)                     // nothing is sent
        model.input = "my question"
        model.insertQuotedSelection("again")
        #expect(model.input == "> again\n\nmy question")
    }
}

@MainActor final class ManualScheduler: OneShotScheduling {
    private struct Pending { var id: Int; var due: Double; var body: @MainActor () -> Void }
    private var now = 0.0
    private var pending: [Pending] = []
    private var nextID = 0
    var pendingCount: Int { pending.count }

    func schedule(after seconds: Double, _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        nextID += 1
        let id = nextID
        pending.append(Pending(id: id, due: now + seconds, body: body))
        return ObservationToken { [self] in
            MainActor.assumeIsolated { pending.removeAll { $0.id == id } }
        }
    }

    func advance(by seconds: Double) {
        let target = now + seconds
        while let next = pending.filter({ $0.due <= target }).min(by: { $0.due < $1.due }) {
            now = next.due
            pending.removeAll { $0.id == next.id }
            next.body()
        }
        now = target
    }
}

@MainActor @Suite struct ClaudeFeatureV2Tests {
    @Test func theSettingsIntroNamesTheRealShortcutOrTheCommandBar() {
        let bound = ClaudeSettingsView.introText(shortcut: "⌘⇧K")
        #expect(bound.contains("press ⌘⇧K") && !bound.contains("⌃⌥A"))
        let unbound = ClaudeSettingsView.introText(shortcut: nil)
        #expect(unbound.contains("command bar") && !unbound.contains("press "))
    }

    @Test func settingsPaneListsWhatLeavesTheMacIncludingTelemetry() {
        let text = ClaudeSettingsView.whatLeavesTheMac
        #expect(text.contains("sensor readings"))
        #expect(text.contains("serial numbers"))
    }

    @Test func theAskVerbIsOutwardAndLivesWhileRunning() throws {
        let env = TestEnvironment(key: nil)
        let feature = ClaudeFeature(context: env.context)
        #expect(env.context.verbs.verb("claude.ask") == nil)
        feature.start()
        let verb = env.context.verbs.verb("claude.ask")
        #expect(verb?.feature == .claude)
        #expect(verb?.effect([:]) == .outward)
        #expect(verb?.parameters.map(\.name) == ["prompt", "output", "model"])
        #expect(verb?.parameters.map(\.isRequired) == [true, false, false])
        try VerbSignatureSync.check(env.context.verbs.all.filter { $0.feature == .claude }, prefix: "claude.")
        feature.stop()
        #expect(env.context.verbs.verb("claude.ask") == nil)
    }

    @Test func theAskVerbWithoutAKeyFailsAndSendsNothing() async {
        let env = TestEnvironment(key: nil)
        let feature = ClaudeFeature(context: env.context)
        feature.start()
        defer { feature.stop() }
        let outcome = await env.context.verbs.run("claude.ask", ["prompt": .text("hi")], context: VerbContext(initiator: .user))
        #expect(outcome == .failed(ClaudeError.missingKey.userMessage))
        let missing = await env.context.verbs.run("claude.ask", [:], context: VerbContext(initiator: .user))
        if case .failed(let reason) = missing { #expect(reason.contains("Prompt is required")) } else { Issue.record("expected failure") }
    }

    @Test func describeNamesTheModelAndOutput() async throws {
        let env = TestEnvironment(key: nil)
        let feature = ClaudeFeature(context: env.context)
        feature.start()
        defer { feature.stop() }
        let verb = try #require(env.context.verbs.verb("claude.ask"))
        let text = await verb.describe(["prompt": .text("Why is it warm?"), "output": .choice("notification"), "model": .choice("opus")])
        #expect(text == "Send \"Why is it warm?\" to Claude (opus) and show the answer as a notification.")
    }

    @Test func chatAndPopoverLayOutNatively() {
        let env = TestEnvironment()
        let (client, _) = makeClient([])
        let chat = ChatModel(engine: ChatEngine(client: client, toolBox: nil), context: env.context, model: .opus,
                             scheduler: ManualScheduler())
        chat.refreshState()
        chat.offerSelectionChip()
        let host = NSHostingView(rootView: ChatView(model: chat, close: {}))
        host.frame = NSRect(origin: .zero, size: ClaudeFeature.chatSize)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)

        let selection = SelectionModel(client: client, context: env.context, defaultModel: { .opus })
        selection.load(.success(CapturedSelection(text: "Some selected text", source: .accessibility, element: nil,
                                                  targetApp: nil)), hasKey: true)
        let popover = NSHostingView(rootView: SelectionView(model: selection))
        popover.layoutSubtreeIfNeeded()
        #expect(popover.fittingSize.width >= SelectionPanelText.width)
    }

    @Test func openInChatHandsTheSelectionToTheFeature() {
        let env = TestEnvironment()
        let (client, _) = makeClient([])
        let model = SelectionModel(client: client, context: env.context, defaultModel: { .opus })
        var received: String?
        model.openInChat = { received = $0 }
        model.moveToChat()                                  // no selection yet: nothing happens
        #expect(received == nil)
        model.load(.success(CapturedSelection(text: "quote me", source: .accessibility, element: nil, targetApp: nil)), hasKey: true)
        model.moveToChat()
        #expect(received == "quote me")
    }
}

// MARK: - read_telemetry (spec 10.8)

@MainActor @Suite struct ReadTelemetryTests {
    private func makeHub() -> FakeSensorHub {
        let hub = FakeSensorHub(catalog: [
            FakeSensorHub.descriptor("battery.percent", unit: .percent, title: "Battery"),
            FakeSensorHub.descriptor("thermal.soc.max", unit: .celsius, title: "SoC temperature"),
            FakeSensorHub.descriptor("cpu.load.perCore", unit: .percent, title: "Per-core load"),
            FakeSensorHub.descriptor("wifi.ssid", title: "Wi-Fi network", isIdentifying: true),
            FakeSensorHub.descriptor("system.serial", title: "Serial number", isIdentifying: true),
        ])
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        hub.publish([
            MetricReading(id: "battery.percent", value: .number(81.456), date: now),
            MetricReading(id: "thermal.soc.max", value: .number(44.04), date: now, quality: .estimated),
            MetricReading(id: "cpu.load.perCore", value: .vector([10, 20.25, 30]), date: now),
            MetricReading(id: "wifi.ssid", value: .text("Home-Network-42"), date: now),
            MetricReading(id: "system.serial", value: .text("C02SECRET1234"), date: now),
        ])
        return hub
    }

    private func run(_ hub: any SensorHubProviding, categories: String? = nil) async -> ToolOutput {
        let env = TestEnvironment()
        env.context.sensors = hub
        var input: [String: JSON] = [:]
        if let categories { input["categories"] = .string(categories) }
        return await ReadTelemetryTool().run(input: input, context: env.context)
    }

    @Test func policyIsAutoAndTheParameterIsOptional() {
        #expect(ReadTelemetryTool().policy(for: [:]) == .auto)
        #expect(ReadTelemetryTool.validate([:]) == nil)
        #expect(ReadTelemetryTool.validate(["categories": .string("power")]) == nil)
        #expect(ReadTelemetryTool.definition["input_schema"]?["required"] == [])
        #expect(ReadTelemetryTool.definition["strict"] == true)
    }

    @Test func itIsTheLastOfTheStandardTools() {
        #expect(ToolBox.standardTools.last.map { type(of: $0).name } == "read_telemetry")
    }

    @Test func outputIsJSONWithoutIdentifyingMetrics() async throws {
        let output = await run(makeHub())
        #expect(!output.isError)
        // Nothing identifying appears anywhere in the text, by name or by value.
        for secret in ["Home-Network-42", "C02SECRET1234", "wifi.ssid", "system.serial", "Serial number", "Wi-Fi network"] {
            #expect(!output.text.contains(secret), "leaked \(secret)")
        }
        let json = try JSON.parse(output.text)
        let metrics = try #require(json["metrics"]?.arrayValue)
        // Category order (power, thermal, compute), as the export lists them.
        #expect(metrics.compactMap { $0["id"]?.stringValue } == ["battery.percent", "thermal.soc.max", "cpu.load.perCore"])
        #expect(json["schema"] == "qalm.snapshot/1")
        #expect(json["takenAt"]?.stringValue != nil)
        #expect(json["truncated"] == nil)
    }

    @Test func itIsTheExportEncodingWithTheHostBlock() async throws {
        let hub = makeHub()
        hub.catalog.append(FakeSensorHub.descriptor("system.model", title: "Model"))
        hub.publish("system.model", .text("Mac16,12"))
        let text = await run(hub).text
        let readings = await hub.snapshot(Set(MetricCategory.allCases))
        let json = try JSON.parse(text)
        #expect(json["host"]?["model"] == "Mac16,12")
        #expect(json["metrics"]?.arrayValue?.allSatisfy { $0["history"] == nil } == true)
        // Byte for byte what Core's encoder (the export's) writes, apart from the time stamp.
        let expected = try SnapshotEncoder.json(SnapshotEncoder.document(
            readings: readings, descriptor: { hub.descriptor($0) }, includeIdentifiers: false,
            takenAt: Date(timeIntervalSince1970: 0)))
        func strip(_ s: String) -> String {
            s.replacingOccurrences(of: #""takenAt" : "[^"]*""#, with: "", options: .regularExpression)
        }
        #expect(strip(text) == strip(expected))
    }

    @Test func valuesCarryUnitQualityAndCategory() async throws {
        let json = try JSON.parse(await run(makeHub()).text)
        let byID = Dictionary(uniqueKeysWithValues: (json["metrics"]?.arrayValue ?? []).map { ($0["id"]!.stringValue!, $0) })
        let battery = try #require(byID["battery.percent"])
        #expect(battery["unit"]?.stringValue == "%")
        #expect(battery["category"] == "power")
        #expect(battery["quality"] == "measured")
        #expect(battery["title"] == "Battery")
        #expect(battery["state"] == "normal")
        #expect(battery["source"]?["class"] == "P")
        #expect(battery["source"]?["detail"] == "FakeSensorHub")
        #expect(battery["sampledAt"]?.stringValue?.hasSuffix("Z") == true)
        #expect(byID["thermal.soc.max"]?["quality"] == "estimated")
        #expect(byID["thermal.soc.max"]?["unit"]?.stringValue == "°C")
        #expect(byID["cpu.load.perCore"]?["value"]?.arrayValue?.count == 3)
    }

    @Test func categoriesFilterTheSnapshotAndAreForgiving() async throws {
        let hub = makeHub()
        let power = try JSON.parse(await run(hub, categories: "power").text)
        #expect(power["metrics"]?.arrayValue?.compactMap { $0["id"]?.stringValue } == ["battery.percent"])
        let two = try JSON.parse(await run(hub, categories: " Power ; THERMAL ").text)
        #expect(two["metrics"]?.arrayValue?.count == 2)
        let all = try JSON.parse(await run(hub, categories: "all").text)
        #expect(all["metrics"]?.arrayValue?.count == 3)
        // Identifying categories can be asked for, and still return nothing identifying.
        let connectivity = try JSON.parse(await run(hub, categories: "connectivity").text)
        #expect(connectivity["metrics"]?.arrayValue?.isEmpty == true)
        #expect(connectivity["note"]?.stringValue != nil)
    }

    @Test func anUnknownCategoryIsAnErrorListingTheValidOnes() async {
        let output = await run(makeHub(), categories: "power, gizmo")
        #expect(output.isError)
        #expect(output.text.contains("gizmo"))
        #expect(output.text.contains("audioCapture"))
    }

    @Test func oneSnapshotPerCall() async {
        let hub = makeHub()
        _ = await run(hub, categories: "power")
        #expect(hub.snapshotCount == 1)
    }

    @Test func withSensorsOffItSaysSoAndReadsNothing() async {
        let output = await run(NoSensors())
        #expect(output.isError)
        #expect(output.text.contains("switched off"))
    }

    @Test func aHugeCatalogIsCutAtAWholeMetric() async throws {
        let ids = (0..<2_000).map { MetricID(rawValue: "thermal.fake\($0)") }
        let hub = FakeSensorHub(catalog: ids.map { FakeSensorHub.descriptor($0, unit: .celsius, title: String(repeating: "T", count: 40)) })
        hub.publish(ids.map { MetricReading(id: $0, value: .number(40)) })
        let text = await run(hub, categories: "system").text
        #expect(text.utf8.count < TelemetrySnapshot.maxBytes + 2_000)
        let json = try JSON.parse(text)
        #expect(json["truncated"] == true)
        #expect((json["metrics"]?.arrayValue?.count ?? 0) < 2_000)
    }

    @Test func categoryParsingAcceptsSnakeCase() {
        #expect(TelemetrySnapshot.parseCategories("audio_capture") == .success([.audioCapture]))
        #expect(TelemetrySnapshot.parseCategories("") == .success(Set(MetricCategory.allCases)))
        #expect(TelemetrySnapshot.parseCategories(nil) == .success(Set(MetricCategory.allCases)))
        #expect(TelemetrySnapshot.parseCategories("x") == .failure(.init(names: ["x"])))
    }

    @Test func theChatModelRunsItWithoutAPrompt() async {
        let confirmer = FakeConfirmer()
        let env = TestEnvironment(confirmer: confirmer)
        env.context.sensors = makeHub()
        let box = ToolBox(context: env.context)
        let out = await box.output(name: "read_telemetry", inputJSON: Data(#"{"categories":"power"}"#.utf8))
        #expect(!out.isError)
        #expect(confirmer.requests.isEmpty)               // policy .auto: no prompt in chat
    }
}

// MARK: - Automation runs never use a tool silently (spec 10B.3)

@MainActor @Suite struct AlwaysConfirmTests {
    @Test func everyPolicyBecomesConfirmEveryTime() {
        let env = TestEnvironment()
        let box = ToolBox(context: env.context, alwaysConfirm: true)
        let log = RunLog()
        #expect(box.effectivePolicy(of: FakeTool(fixedPolicy: .auto, log: log), for: [:]) == .confirmEveryTime(.normal))
        #expect(box.effectivePolicy(of: FakeTool(fixedPolicy: .confirmOncePerConversation(.outward), log: log), for: [:])
                == .confirmEveryTime(.outward))
        #expect(box.effectivePolicy(of: FakeTool(fixedPolicy: .confirmEveryTime(.destructive), log: log), for: [:])
                == .confirmEveryTime(.destructive))
        let chat = ToolBox(context: env.context)
        #expect(chat.effectivePolicy(of: FakeTool(fixedPolicy: .auto, log: log), for: [:]) == .auto)
    }

    @Test func anAutoToolAsksAndDoesNotRunWhenDeclined() async {
        let confirmer = FakeConfirmer(defaultAnswer: false)
        let env = TestEnvironment(confirmer: confirmer)
        let log = RunLog()
        let box = ToolBox(tools: [FakeTool(fixedPolicy: .auto, log: log)], context: env.context, alwaysConfirm: true)
        let out = await box.output(name: "fake_tool", inputJSON: Data(#"{"value":"x"}"#.utf8))
        #expect(out == .declined)
        #expect(confirmer.requests.count == 1)
        #expect(log.runs.isEmpty)
    }

    @Test func aOncePerConversationToolStillAsksEveryTime() async {
        let confirmer = FakeConfirmer(defaultAnswer: true)
        let env = TestEnvironment(confirmer: confirmer)
        let log = RunLog()
        let box = ToolBox(tools: [FakeTool(fixedPolicy: .confirmOncePerConversation(.outward), log: log)],
                          context: env.context, alwaysConfirm: true)
        _ = await box.output(name: "fake_tool", inputJSON: Data(#"{"value":"x"}"#.utf8))
        _ = await box.output(name: "fake_tool", inputJSON: Data(#"{"value":"y"}"#.utf8))
        #expect(confirmer.requests.count == 2)
        #expect(log.runs.count == 2)
    }
}

// MARK: - claude.ask end to end on a mocked API

fileprivate struct Delivery { var verb: String; var params: [String: VerbValue]; var initiator: Initiator }
@MainActor fileprivate final class DeliveryLog { var items: [Delivery] = [] }

@MainActor @Suite struct ClaudeAskRunnerTests {

    /// Registers recording stand-ins for the Island's two Ambient verbs.
    private func registerAmbient(_ env: TestEnvironment, into deliveries: DeliveryLog) {
        for id in ["ambient.alert", "ambient.notify"] {
            env.context.verbs.register(Verb(
                id: id, title: id, feature: .island,
                parameters: [VerbParameter(name: "text", title: "Text", kind: .text),
                             VerbParameter(name: "title", title: "Title", kind: .text, isRequired: false)],
                effect: .benign, describe: { _ in "" },
                run: { params, ctx in
                    deliveries.items.append(Delivery(verb: id, params: params, initiator: ctx.initiator))
                    return .done(nil)
                }))
        }
    }

    @Test func theIslandOutputShowsTheAnswerInAppAndPostsNoSystemNotification() async {
        let env = TestEnvironment()
        let log = DeliveryLog()
        registerAmbient(env, into: log)
        let (client, script) = makeClient([streamResponse(Transcripts.plainText(["It is ", "warm."]))])
        let outcome = await AskRunner(client: client, context: env.context)
            .run(prompt: "Why is it warm?", model: .haiku, output: .island, initiator: .automation(ruleID: "r1"))
        #expect(outcome == .done("It is warm."))
        #expect(log.items.isEmpty)                         // no ambient.alert: its hidden-Island fallback is a system notification
        #expect(env.notices.shown.first?.message == "It is warm.")
        #expect(env.notices.shown.first?.title == "Claude")
        #expect(script.requestCount == 1)
    }

    @Test func theNotificationOutputPostsAFixedBodyWithNoAnswerText() async {
        let env = TestEnvironment()
        let log = DeliveryLog()
        registerAmbient(env, into: log)
        let secret = "Your selection said: hunter2 and the clipboard held 4111 1111 1111 1111."
        let (client, _) = makeClient([streamResponse(Transcripts.plainText([secret]))])
        let outcome = await AskRunner(client: client, context: env.context)
            .run(prompt: "p", model: .opus, output: .notification, initiator: .automation(ruleID: "r1"))
        #expect(outcome == .done(secret))
        #expect(log.items.map(\.verb) == ["ambient.notify"])
        #expect(log.items.first?.initiator == .automation(ruleID: "r1"))
        let body = log.items.first?.params["text"]
        #expect(body == .text(AskRunner.notificationBody))
        for (_, value) in log.items.first?.params ?? [:] {
            guard case .text(let text) = value else { continue }
            #expect(!text.contains("hunter2") && !text.contains("4111") && !text.contains("selection"))
        }
        #expect(env.notices.shown.first?.message == secret)  // the full answer stays in the app
    }

    @Test func withoutTheAmbientVerbsTheAnswerFallsBackToADismissibleCoreNotice() async {
        let env = TestEnvironment()
        let (client, _) = makeClient([streamResponse(Transcripts.plainText(["Done."]))])
        let outcome = await AskRunner(client: client, context: env.context).run(prompt: "p", model: .opus, output: .notification)
        #expect(outcome == .done("Done."))
        #expect(env.notices.shown.first?.message == "Done.")
        #expect(env.notices.shown.first?.title == "Claude")
        #expect(env.notices.shown.first?.actions.map(\.id) == ["dismiss"])
    }

    @Test func aToolCallInsideARunAsksForConfirmationAndDeclineMeansItDoesNotRun() async {
        let confirmer = FakeConfirmer(defaultAnswer: false)
        let env = TestEnvironment(confirmer: confirmer)
        let (client, script) = makeClient([
            streamResponse(Transcripts.oneTool(name: "read_telemetry", input: [#"{"categories":"power"}"#])),
            streamResponse(Transcripts.plainText(["I could not read it."])),
        ])
        let outcome = await AskRunner(client: client, context: env.context)
            .run(prompt: "battery?", model: .haiku, output: .notification, initiator: .automation(ruleID: "r1"))
        #expect(outcome == .done("I could not read it."))
        #expect(confirmer.requests.count == 1)              // read_telemetry runs unasked in chat, not here
        #expect(confirmer.requests.first?.title.contains("read_telemetry") == true)
        #expect(script.requestCount == 2)
    }

    @Test func missingKeyEmptyAndOversizePromptsNeverReachTheNetwork() async {
        let noKey = TestEnvironment(key: nil)
        let (client, script) = makeClient([])
        #expect(await AskRunner(client: client, context: noKey.context).run(prompt: "hi", model: .haiku, output: .island)
                == .failed(ClaudeError.missingKey.userMessage))
        let env = TestEnvironment()
        let runner = AskRunner(client: client, context: env.context)
        #expect(await runner.run(prompt: "  \n ", model: .haiku, output: .island) == .failed("The prompt is empty."))
        if case .failed(let reason) = await runner.run(prompt: String(repeating: "x", count: AskRunner.maxPromptCharacters + 1),
                                                       model: .haiku, output: .island) {
            #expect(reason.contains("longer than"))
        } else {
            Issue.record("an oversize prompt must fail")
        }
        #expect(script.requestCount == 0)
    }

    @Test func anApiErrorIsReportedAsAFailure() async {
        let env = TestEnvironment()
        let (client, _) = makeClient([MockURLProtocol.Response(status: 401, headers: [:],
            body: Data(#"{"error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8))])
        let outcome = await AskRunner(client: client, context: env.context).run(prompt: "hi", model: .haiku, output: .island)
        #expect(outcome == .failed(ClaudeError.unauthorized("invalid x-api-key").userMessage))
        #expect(env.notices.shown.isEmpty)
    }

    @Test func longAnswersAreShortenedForDisplayOnly() async {
        let long = String(repeating: "a", count: 900)
        let env = TestEnvironment()
        let (client, _) = makeClient([streamResponse(Transcripts.plainText([long]))])
        let outcome = await AskRunner(client: client, context: env.context).run(prompt: "p", model: .haiku, output: .notification)
        #expect(outcome == .done(long))
        #expect(env.notices.shown.first?.message.count == AskRunner.maxDisplayCharacters + 1)   // no Ambient verbs: the notice
    }
}
