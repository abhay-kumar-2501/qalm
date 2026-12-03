import Foundation
import Synchronization
import Testing
@testable import QalmCore

// Contract r4 (on-device agent PRD 4.2): RoutedAutopilotModel over stub providers.

/// A provider that records what it was asked and answers from a script.
final class StubModelProvider: AutopilotModelProvider {
    enum Answer: Sendable {
        case text(String)
        case needsLargerModel(String)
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

@Suite struct RoutedAutopilotModelTests {
    @Test func noLocalProviderPassesEveryRequestThroughUnchanged() async throws {
        let cloud = StubModelProvider(.anthropic, tier: .frontier, offline: false)
        let routed = RoutedAutopilotModel(cloud: cloud)
        var sent: [AutopilotModelRequest] = []
        for purpose in AutopilotModelRequest.Purpose.allCases {
            for escalated in [false, true] {
                let r = request(purpose, escalated: escalated)
                sent.append(r)
                let turn = try await routed.turn(r)
                #expect(turn.text == "anthropic answered")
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
        #expect(routed.lastServedProvider(for: .act) == .anthropic)
    }

    @Test func missingKeyOnTodaysPathStillReachesTheCloud() async throws {
        // Today the call itself reports the missing key; routing must not change that.
        let cloud = StubModelProvider(.anthropic, tier: .frontier, offline: false)
        let routed = RoutedAutopilotModel(cloud: cloud, context: { ModelRoutingContext(keyPresent: false) })
        _ = try await routed.turn(request(.act))
        #expect(cloud.requests.count == 1)
    }

    @Test func noProvidersRefuses() async {
        let routed = RoutedAutopilotModel(cloud: nil)
        #expect(await refusalReason { _ = try await routed.turn(request(.act)) } == .noProvider)
    }

    @Test func offlineOnlyWithOnlyCloudSendsNothing() async {
        let cloud = StubModelProvider(.anthropic, tier: .frontier, offline: false)
        let routed = RoutedAutopilotModel(cloud: cloud, context: { ModelRoutingContext(offlineOnly: true) })
        #expect(await refusalReason { _ = try await routed.turn(request(.read)) } == .offlineOnly)
        #expect(cloud.requests.isEmpty)
    }

    @Test func localServesWhatItCanAndHintsReachIt() async throws {
        let cloud = StubModelProvider(.anthropic, tier: .frontier, offline: false)
        let apple = StubModelProvider(.appleSystem, tier: .small)
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [apple],
                                          context: { ModelRoutingContext(setting: .onThisMac) })
        let hints = AutopilotModelHints(argumentEnums: ["calendar_add": ["calendar": ["Home", "Work"]]])
        let turn = try await routed.turn(request(.classify), hints: hints)
        #expect(turn.text == "apple.system answered")
        #expect(apple.receivedHints == [hints])
        #expect(cloud.requests.isEmpty)
        #expect(routed.lastServedProvider(for: .classify) == .appleSystem)
    }

    @Test func consentRevokedMidTaskStopsTheNextCloudTurn() async throws {
        let cloud = StubModelProvider(.anthropic, tier: .frontier, offline: false)
        let apple = StubModelProvider(.appleSystem, tier: .small)
        let box = RoutingContextBox(ModelRoutingContext(setting: .onThisMacOfferClaude, cloudConsent: true))
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [apple], context: { box.current })
        _ = try await routed.turn(request(.plan))
        #expect(cloud.requests.count == 1)
        box.set { $0.cloudConsent = false }
        #expect(await refusalReason { _ = try await routed.turn(request(.plan)) } == .cloudConsentRequired)
        #expect(cloud.requests.count == 1)
        // The local tier keeps serving what it can.
        _ = try await routed.turn(request(.classify))
        #expect(apple.requests.count == 1)
    }

    @Test func needsDownloadRefusesWithTheSize() async throws {
        let cloud = StubModelProvider(.anthropic, tier: .frontier, offline: false)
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
        let cloud = StubModelProvider(.anthropic, tier: .frontier, offline: false, availability: .unavailable(reason: "Down"))
        let apple = StubModelProvider(.appleSystem, tier: .small, availability: .unavailable(reason: "Apple Intelligence is off."))
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [apple],
                                          context: { ModelRoutingContext(setting: .onThisMacOfferClaude, cloudConsent: true) })
        #expect(await refusalReason { _ = try await routed.turn(request(.classify)) }
            == .unavailable(provider: .appleSystem, reason: "Apple Intelligence is off."))
    }

    @Test func abstainingClimbsAndTheFloorStays() async throws {
        let cloud = StubModelProvider(.anthropic, tier: .frontier, offline: false)
        let apple = StubModelProvider(.appleSystem, tier: .small, answers: [.needsLargerModel("Too long for the small model.")])
        let main = StubModelProvider("llama.granite-4.1-3b", tier: .main)
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [apple, main],
                                          context: { ModelRoutingContext(setting: .onThisMac) })
        let turn = try await routed.turn(request(.read))
        #expect(turn.text == "llama.granite-4.1-3b answered")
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
        let cloud = StubModelProvider(.anthropic, tier: .frontier, offline: false)
        let main = StubModelProvider("llama.granite-4.1-3b", tier: .main, answers: [.needsLargerModel("Needs a plan.")])
        let routed = RoutedAutopilotModel(cloud: cloud, locals: [main],
                                          context: { ModelRoutingContext(setting: .onThisMacOfferClaude) })
        #expect(await refusalReason { _ = try await routed.turn(request(.act)) } == .cloudConsentRequired)
        #expect(cloud.requests.isEmpty)
        #expect(routed.floor(for: .act) == .large)
    }

    @Test func climbingOnThisMacEndsInTheHonestRefusal() async {
        let main = StubModelProvider("llama.granite-4.1-3b", tier: .main, answers: [.needsLargerModel("Needs a plan.")])
        let routed = RoutedAutopilotModel(cloud: nil, locals: [main], context: { ModelRoutingContext(setting: .onThisMac) })
        #expect(await refusalReason { _ = try await routed.turn(request(.act)) } == .localOnly)
    }

    @Test func hintsCanRaiseTheFloor() async throws {
        let apple = StubModelProvider(.appleSystem, tier: .small)
        let main = StubModelProvider("llama.granite-4.1-3b", tier: .main)
        let routed = RoutedAutopilotModel(cloud: nil, locals: [apple, main], context: { ModelRoutingContext(setting: .onThisMac) })
        _ = try await routed.turn(request(.read), hints: AutopilotModelHints(minimumTier: .main))
        #expect(apple.requests.isEmpty && main.requests.count == 1)
        #expect(routed.floor(for: .read) == nil)  // a hint is per request, not a climb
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
        let cloud = StubModelProvider(.anthropic, tier: .frontier, offline: false)
        let routed = RoutedAutopilotModel(cloud: cloud)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await routed.turn(request(.act))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(cloud.requests.isEmpty)
    }
}
