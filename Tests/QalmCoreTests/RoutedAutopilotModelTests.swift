import Foundation
import Synchronization
import Testing
@testable import QalmCore

// Contract r4 (on-device agent PRD 4.2): RoutedAutopilotModel over stub providers.

/// A latch a stub turn waits on, so a test can hold one turn open while another runs.
final class TurnGate: Sendable {
    private let open = Mutex(false)
    func release() { open.withLock { $0 = true } }
    func wait() async throws {
        while !open.withLock({ $0 }) {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// A provider that records what it was asked and answers from a script.
final class StubModelProvider: AutopilotModelProvider {
    enum Answer: Sendable {
        case text(String)
        case needsLargerModel(String)
        /// Waits for the gate, then answers with the default text.
        case wait(TurnGate)
    }

    let id: ModelProviderID
    let capabilities: ModelCapabilities
    private let state: Mutex<(availability: ModelAvailability, answers: [Answer], requests: [AutopilotModelRequest],
                              hints: [AutopilotModelHints?], availabilityProbes: Int)>

    init(_ id: ModelProviderID, tier: ModelTier, offline: Bool = true, availability: ModelAvailability = .ready,
         answers: [Answer] = []) {
        self.id = id
        self.capabilities = ModelCapabilities(tier: tier, contextTokens: 4_096, maxOutputTokens: 1_024, schemaSupport: .guided,
                                              singlePassToolCalls: false, runtimeEnums: true, acceptsImages: false,
                                              reusesPrefix: false, offline: offline, residentBytes: 0)
        state = Mutex((availability, answers, [], [], 0))
    }

    var requests: [AutopilotModelRequest] { state.withLock { $0.requests } }
    var receivedHints: [AutopilotModelHints?] { state.withLock { $0.hints } }
    var availabilityProbes: Int { state.withLock { $0.availabilityProbes } }
    func setAvailability(_ a: ModelAvailability) { state.withLock { $0.availability = a } }

    func availability() async -> ModelAvailability {
        state.withLock { s in
            s.availabilityProbes += 1
            return s.availability
        }
    }

    func tokenCount(_ request: AutopilotModelRequest) async -> Int { ModelTokenEstimate.conservative(request) }

    func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        try await turn(request, hints: nil)
    }

    func turn(_ request: AutopilotModelRequest, hints: AutopilotModelHints?) async throws -> AutopilotModelTurn {
        try Task.checkCancellation()
        let answer = state.withLock { s -> Answer in
            s.requests.append(request)
            s.hints.append(hints)
            return s.answers.isEmpty ? .text("\(id.rawValue) answered") : s.answers.removeFirst()
        }
        switch answer {
        case .text(let text): return ScriptedAutopilotModel.textTurn(text)
        case .needsLargerModel(let reason): throw AutopilotProviderError.needsLargerModel(reason: reason)
        case .wait(let gate):
            try await gate.wait()
            return ScriptedAutopilotModel.textTurn("\(id.rawValue) answered")
        }
    }
}

/// A context the test can change between turns (consent revoked mid-task).
final class RoutingContextBox: Sendable {
    private let value: Mutex<ModelRoutingContext>
    init(_ context: ModelRoutingContext) { value = Mutex(context) }
    func set(_ change: (inout ModelRoutingContext) -> Void) { value.withLock { change(&$0) } }
    var current: ModelRoutingContext { value.withLock { $0 } }
}

private func request(_ purpose: AutopilotModelRequest.Purpose, escalated: Bool = false) -> AutopilotModelRequest {
    AutopilotModelRequest(purpose: purpose, system: "You are qalm.",
                          messages: [["role": "user", "content": "Rename the files on my Desktop."]],
                          tools: purpose == .act ? [["name": "files_rename", "input_schema": ["type": "object"]]] : [],
                          outputSchema: purpose == .classify ? ["type": "object"] : nil, escalated: escalated)
}

private func refusalReason(_ body: () async throws -> Void) async -> ModelRoutingRefusal.Reason? {
    do {
        try await body()
        return nil
    } catch AutopilotProviderError.providerUnavailable(let refusal) {
        return refusal.reason
    } catch {
        return nil
    }
}

private func cloudStub(_ answers: [StubModelProvider.Answer] = [], availability: ModelAvailability = .ready) -> StubModelProvider {
    StubModelProvider(.anthropic, tier: .frontier, offline: false, availability: availability, answers: answers)
}

@Suite struct RoutedAutopilotModelTests {
    @Test func claudeSettingPassesEveryRequestThroughUnchanged() async throws {
        let cloud = cloudStub()
        let routed = RoutedAutopilotModel(cloud: cloud)
        var sent: [AutopilotModelRequest] = []
        for purpose in AutopilotModelRequest.Purpose.allCases {
            for escalated in [false, true] {
                let r = request(purpose, escalated: escalated)
                sent.append(r)
                let routedTurn = try await routed.routedTurn(r, hints: nil)
                #expect(routedTurn.turn.text == "anthropic answered")
                #expect(routedTurn.provider == .anthropic)
                #expect(routedTurn.purpose == purpose && routedTurn.escalated == escalated)
                #expect(!routedTurn.isLocal)
            }
        }
        #expect(cloud.requests == sent)
        // Byte-identical: what reached the cloud encodes exactly as what the engine built.
        for (a, b) in zip(cloud.requests, sent) {
            #expect(JSON.array(a.messages).encoded() == JSON.array(b.messages).encoded())
            #expect(JSON.array(a.tools).encoded() == JSON.array(b.tools).encoded())
            #expect(a.outputSchema?.encoded() == b.outputSchema?.encoded())
            #expect(a.system == b.system)
        }
    }

    @Test func missingKeyOnTodaysPathStillReachesTheCloud() async throws {
        // Today the call itself reports the missing key; routing must not change that.
        let cloud = cloudStub()
        let routed = RoutedAutopilotModel(cloud: cloud, context: { ModelRoutingContext(keyPresent: false) })
        _ = try await routed.turn(request(.act))
        #expect(cloud.requests.count == 1)
    }

    @Test func noProvidersRefuses() async {
        #expect(await refusalReason { _ = try await RoutedAutopilotModel(cloud: nil).turn(request(.act)) } == .claudeNotSetUp)
        let local = RoutedAutopilotModel(cloud: nil, context: { ModelRoutingContext(setting: .onThisMacOfferClaude) })
        #expect(await refusalReason { _ = try await local.turn(request(.act)) } == .noProvider)
    }

    /// Review blocker: with no usable local provider, a local setting must not send to the cloud
    /// without consent (it did when rule 1 also covered "no locals").
    @Test func localSettingWithNoLocalNeverReachesTheCloudSilently() async throws {
        let cloud = cloudStub()
        let misdescribed = StubModelProvider(.appleSystem, tier: .small, offline: false)
        let box = RoutingContextBox(ModelRoutingContext(setting: .onThisMacOfferClaude))
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [misdescribed], context: { box.current })
        #expect(routed.locals.isEmpty)
        #expect(await refusalReason { _ = try await routed.turn(request(.classify)) } == .cloudConsentRequired(download: nil))
        box.set { $0.setting = .onThisMac; $0.cloudConsent = true }
        #expect(await refusalReason { _ = try await routed.turn(request(.classify)) } == .noLocalModel)
        #expect(cloud.requests.isEmpty)
        box.set { $0.setting = .onThisMacOfferClaude }
        #expect(try await routed.routedTurn(request(.classify), hints: nil).provider == .anthropic)
    }

    @Test func offlineOnlyWithOnlyCloudSendsNothing() async {
        let cloud = cloudStub()
        let routed = RoutedAutopilotModel(cloud: cloud, context: { ModelRoutingContext(offlineOnly: true) })
        #expect(await refusalReason { _ = try await routed.turn(request(.read)) } == .offlineOnly)
        #expect(cloud.requests.isEmpty)
    }

    @Test func localServesWhatItCanAndHintsReachIt() async throws {
        let cloud = cloudStub()
        let apple = StubModelProvider(.appleSystem, tier: .small)
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [apple],
                                          context: { ModelRoutingContext(setting: .onThisMac) })
        let hints = AutopilotModelHints(argumentEnums: ["calendar_add": ["calendar": ["Home", "Work"]]], stage: .choose)
        let answered = try await routed.routedTurn(request(.classify), hints: hints)
        #expect(answered.turn.text == "apple.system answered")
        #expect(answered.provider == .appleSystem && answered.isLocal)
        #expect(apple.receivedHints == [hints])
        #expect(cloud.requests.isEmpty)
    }

    @Test func stageHintRoutesChooseAndFill() async throws {
        let apple = StubModelProvider(.appleSystem, tier: .small)
        let main = StubModelProvider("llama.granite-4.1-3b", tier: .main)
        let routed = RoutedAutopilotModel(cloud: nil, locals: [apple, main], context: { ModelRoutingContext(setting: .onThisMac) })
        #expect(try await routed.routedTurn(request(.act), hints: AutopilotModelHints(stage: .choose)).provider == .appleSystem)
        #expect(try await routed.routedTurn(request(.act), hints: AutopilotModelHints(stage: .fill)).provider == "llama.granite-4.1-3b")
    }

    /// Review item 6: two overlapping turns of one purpose, one local and one cloud, each report
    /// their own provider (per-purpose "last served" state priced the cloud turn at $0).
    @Test func overlappingTurnsEachReportTheirOwnProvider() async throws {
        let gate = TurnGate()
        let apple = StubModelProvider(.appleSystem, tier: .small, answers: [.wait(gate)])
        let cloud = cloudStub()
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [apple],
                                          context: { ModelRoutingContext(setting: .onThisMacOfferClaude, cloudConsent: true) })
        let first = Task { try await routed.routedTurn(request(.classify), hints: nil) }
        while apple.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        apple.setAvailability(.unavailable(reason: "Busy"))
        let second = try await routed.routedTurn(request(.classify), hints: nil)
        gate.release()
        let firstTurn = try await first.value
        #expect(firstTurn.provider == .appleSystem)
        #expect(second.provider == .anthropic)
        let table = AutopilotPriceTable.defaults
        let usage = Usage(inputTokens: 1_000, outputTokens: 100)
        #expect(table.chargedCost(of: usage, model: firstTurn.provider.rawValue) == 0)
        #expect(table.chargedCost(of: usage, model: second.provider.rawValue) > 0)
    }

    @Test func consentRevokedMidTaskStopsTheNextCloudTurn() async throws {
        let cloud = cloudStub()
        let apple = StubModelProvider(.appleSystem, tier: .small)
        let box = RoutingContextBox(ModelRoutingContext(setting: .onThisMacOfferClaude, cloudConsent: true))
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [apple], context: { box.current })
        _ = try await routed.turn(request(.plan))
        #expect(cloud.requests.count == 1)
        box.set { $0.cloudConsent = false }
        #expect(await refusalReason { _ = try await routed.turn(request(.plan)) } == .cloudConsentRequired(download: nil))
        #expect(cloud.requests.count == 1)
        // The local tier keeps serving what it can.
        _ = try await routed.turn(request(.classify))
        #expect(apple.requests.count == 1)
    }

    @Test func needsDownloadRefusesWithTheSize() async throws {
        let cloud = cloudStub()
        let main = StubModelProvider("llama.granite-4.1-3b", tier: .main, availability: .needsDownload(bytes: 2_100_000_000))
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [main], context: { ModelRoutingContext(setting: .onThisMac) })
        #expect(await refusalReason { _ = try await routed.turn(request(.act)) }
            == .needsDownload(provider: "llama.granite-4.1-3b", bytes: 2_100_000_000))
        #expect(main.requests.isEmpty && cloud.requests.isEmpty)
        // Once downloaded it answers; availability is read on every request, never cached.
        main.setAvailability(.ready)
        #expect(try await routed.turn(request(.act)).text == "llama.granite-4.1-3b answered")
        #expect(main.availabilityProbes == 2)
    }

    @Test func allUnavailableRefuses() async {
        let cloud = cloudStub(availability: .unavailable(reason: "Down"))
        let apple = StubModelProvider(.appleSystem, tier: .small, availability: .unavailable(reason: "Apple Intelligence is off."))
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [apple],
                                          context: { ModelRoutingContext(setting: .onThisMacOfferClaude, cloudConsent: true) })
        #expect(await refusalReason { _ = try await routed.turn(request(.classify)) }
            == .unavailable(provider: .appleSystem, reason: "Apple Intelligence is off."))
    }

    @Test func abstainingClimbsAndTheFloorStays() async throws {
        let cloud = cloudStub()
        let apple = StubModelProvider(.appleSystem, tier: .small, answers: [.needsLargerModel("Too long for the small model.")])
        let main = StubModelProvider("llama.granite-4.1-3b", tier: .main)
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [apple, main],
                                          context: { ModelRoutingContext(setting: .onThisMac) })
        let answered = try await routed.routedTurn(request(.read), hints: nil)
        #expect(answered.provider == "llama.granite-4.1-3b")
        #expect(routed.climbs == [ModelClimb(purpose: .read, from: .appleSystem, to: .main, reason: "Too long for the small model.")])
        #expect(routed.floor(for: .read) == .main)
        // Rungs only go up: the next read in this task skips the small tier.
        _ = try await routed.turn(request(.read))
        #expect(apple.requests.count == 1)
        #expect(main.requests.count == 2)
        // Other purposes keep their own floor.
        _ = try await routed.turn(request(.classify))
        #expect(apple.requests.count == 2)
    }

    @Test func climbingToTheCloudStillNeedsConsent() async {
        let cloud = cloudStub()
        let main = StubModelProvider("llama.granite-4.1-3b", tier: .main, answers: [.needsLargerModel("Needs a plan.")])
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [main],
                                          context: { ModelRoutingContext(setting: .onThisMacOfferClaude) })
        #expect(await refusalReason { _ = try await routed.turn(request(.act)) } == .cloudConsentRequired(download: nil))
        #expect(cloud.requests.isEmpty)
        #expect(routed.floor(for: .act) == .large)
    }

    @Test func climbingOnThisMacEndsInTheHonestRefusal() async {
        let main = StubModelProvider("llama.granite-4.1-3b", tier: .main, answers: [.needsLargerModel("Needs a plan.")])
        let routed = RoutedAutopilotModel(cloud: nil, locals: [main], context: { ModelRoutingContext(setting: .onThisMac) })
        #expect(await refusalReason { _ = try await routed.turn(request(.act)) } == .localOnly)
    }

    /// Nit: an abstention with nowhere higher to go is the typed refusal, not a bare error.
    @Test func abstainingAtTheTopIsTheTypedRefusal() async {
        let cloud = cloudStub([.needsLargerModel("Too hard.")])
        let routed = RoutedAutopilotModel(cloud: cloud)
        #expect(await refusalReason { _ = try await routed.turn(request(.act)) } == .noLargerModel(reason: "Too hard."))
        let top = StubModelProvider("llama.top", tier: .frontier, answers: [.needsLargerModel("Even this can't.")])
        let local = RoutedAutopilotModel(cloud: nil, locals: [top], context: { ModelRoutingContext(setting: .onThisMac) })
        #expect(await refusalReason { _ = try await local.turn(request(.act)) } == .noLargerModel(reason: "Even this can't."))
    }

    @Test func hintsCanRaiseTheFloor() async throws {
        let apple = StubModelProvider(.appleSystem, tier: .small)
        let main = StubModelProvider("llama.granite-4.1-3b", tier: .main)
        let routed = RoutedAutopilotModel(cloud: nil, locals: [apple, main], context: { ModelRoutingContext(setting: .onThisMac) })
        _ = try await routed.turn(request(.read), hints: AutopilotModelHints(minimumTier: .main))
        #expect(apple.requests.isEmpty && main.requests.count == 1)
        #expect(routed.floor(for: .read) == nil)  // a hint is per request, not a climb
    }

    @Test func externalRuntimesOnlyBehindTheDevelopmentFlag() async throws {
        let external = StubModelProvider("external.ollama", tier: .main, offline: false)
        let box = RoutingContextBox(ModelRoutingContext(setting: .onThisMac))
        let routed = RoutedAutopilotModel(cloud: nil, locals: [external], context: { box.current })
        #expect(routed.locals.count == 1)
        #expect(await refusalReason { _ = try await routed.turn(request(.act)) } == .noLocalModel)
        box.set { $0.allowExternalRuntimes = true }
        #expect(try await routed.routedTurn(request(.act), hints: nil).provider == "external.ollama")
        box.set { $0.offlineOnly = true }
        #expect(await refusalReason { _ = try await routed.turn(request(.act)) } == .offlineOnly)
        #expect(external.requests.count == 1)
    }

    @Test func misdescribedLocalsAreDropped() async throws {
        let online = StubModelProvider("llama.online", tier: .main, offline: false)
        let cloudID = StubModelProvider("claude-opus-5-5", tier: .main)
        let first = StubModelProvider("llama.dup", tier: .main)
        let second = StubModelProvider("llama.dup", tier: .main)
        let routed = RoutedAutopilotModel(cloud: nil, locals: [online, cloudID, first, second])
        #expect(routed.locals.map(\.id) == ["llama.dup"])
        #expect(routed.locals.first as? StubModelProvider === first)
    }

    @Test func cancellationStopsBeforeAnyCall() async {
        let cloud = cloudStub()
        let routed = RoutedAutopilotModel(cloud: cloud)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await routed.turn(request(.act))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(cloud.requests.isEmpty)
    }
}
