import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmAutopilot

// Contract r4 (on-device agent PRD 4.2, OD1 exit): the cloud model behind the provider seam.
// With no local provider registered, the request JSON on the wire is byte-for-byte today's.

/// A local provider for routing tests: always ready, answers with a fixed text.
private final class LocalStub: AutopilotModelProvider {
    let id: ModelProviderID
    let capabilities: ModelCapabilities
    private let calls = Mutex(0)

    init(_ id: ModelProviderID, tier: ModelTier) {
        self.id = id
        capabilities = ModelCapabilities(tier: tier, contextTokens: 4_096, maxOutputTokens: 1_024, schemaSupport: .grammar,
                                         singlePassToolCalls: false, runtimeEnums: true, acceptsImages: false,
                                         reusesPrefix: true, offline: true, residentBytes: 2_600_000_000)
    }

    var callCount: Int { calls.withLock { $0 } }
    func availability() async -> ModelAvailability { .ready }
    func tokenCount(_ request: AutopilotModelRequest) async -> Int { ModelTokenEstimate.conservative(request) }
    func turn(_ request: AutopilotModelRequest) async throws -> AutopilotModelTurn {
        try await turn(request, hints: nil)
    }
    func turn(_ request: AutopilotModelRequest, hints: AutopilotModelHints?) async throws -> AutopilotModelTurn {
        calls.withLock { $0 += 1 }
        return AutopilotModelTurn(text: "local", usage: Usage(inputTokens: 500, outputTokens: 50))
    }
}

@Suite(.timeLimit(.minutes(5))) struct ProviderSeamTests {
    private static let end = StreamEvent.turnEnded(stopReason: "end_turn", rawContent: Data("[]".utf8), usage: Usage())

    /// Every purpose, plain and escalated, with tools, a schema and a history.
    private static var requests: [AutopilotModelRequest] {
        AutopilotModelRequest.Purpose.allCases.flatMap { purpose in
            [false, true].map { escalated in
                AutopilotModelRequest(purpose: purpose, system: "You are qalm. Purpose \(purpose.rawValue).",
                                      messages: [["role": "user", "content": "Tidy my Desktop / Downloads, \"now\"."],
                                                 ["role": "assistant", "content": [["type": "text", "text": "On it."]]],
                                                 ["role": "user", "content": "Go."]],
                                      tools: [["name": "files_list", "description": "List a folder.",
                                               "input_schema": ["type": "object", "properties": ["path": ["type": "string"]]]]],
                                      outputSchema: purpose == .act ? nil : ["type": "object", "required": ["ok"],
                                                                             "properties": ["ok": ["type": "boolean"]]],
                                      escalated: escalated)
            }
        }
    }

    /// What reached the wire, one entry per request: the body bytes and the beta header.
    private static func wire(_ streamer: FakeStreamer) -> [(Data, String?)] {
        streamer.requests.map { ($0.body.encoded(), $0.betaHeader) }
    }

    @Test func cloudRequestJSONIsByteIdenticalThroughTheRouter() async throws {
        let all = Self.requests
        let direct = FakeStreamer(all.map { _ in .events([Self.end]) })
        let live = LiveAutopilotModel(client: direct)
        for r in all { _ = try await live.turn(r) }

        let routedStreamer = FakeStreamer(all.map { _ in .events([Self.end]) })
        let routed = RoutedAutopilotModel(cloud: LiveAutopilotModel(client: routedStreamer))
        for r in all { _ = try await routed.turn(r, hints: AutopilotModelHints(minimumTier: .main)) }

        let before = Self.wire(direct), after = Self.wire(routedStreamer)
        #expect(before.count == all.count)
        #expect(after.count == before.count)
        for (a, b) in zip(before, after) {
            #expect(a.0 == b.0)
            #expect(a.1 == b.1)
        }
        #expect(direct.requests == routedStreamer.requests)
    }

    @Test func liveModelIsTheFrontierProvider() async {
        let live = LiveAutopilotModel(client: FakeStreamer([]))
        #expect(live.id == .anthropic)
        #expect(live.capabilities == .anthropicFrontier)
        #expect(live.capabilities.tier == .frontier)
        #expect(!live.capabilities.offline)
        #expect(await live.availability() == .ready)
        let r = AutopilotModelRequest(purpose: .read, system: String(repeating: "a", count: 300), messages: [])
        #expect(await live.tokenCount(r) == 100)
    }

    @Test func missingKeyStillSurfacesFromTheCallAsToday() async {
        let streamer = FakeStreamer([.events([.failed(.missingKey)])])
        let routed = RoutedAutopilotModel(cloud: LiveAutopilotModel(client: streamer),
                                          context: { ModelRoutingContext(keyPresent: false) })
        await #expect(throws: AutopilotModelError.api(.missingKey)) {
            _ = try await routed.turn(AutopilotModelRequest(purpose: .act, system: "s", messages: []))
        }
    }

    @Test func pricingFollowsWhoServedEachTurn() async throws {
        let streamer = FakeStreamer([.events([Self.end]), .events([Self.end]), .events([Self.end])])
        let live = LiveAutopilotModel(client: streamer)
        let apple = LocalStub(.appleSystem, tier: .small)
        let routed = RoutedAutopilotModel(cloud: live, locals: [apple],
                                          context: { ModelRoutingContext(setting: .onThisMacOfferClaude, cloudConsent: true) })
        let table = AutopilotPriceTable.defaults
        let usage = Usage(inputTokens: 500, outputTokens: 50)

        let local = try await routed.routedTurn(AutopilotModelRequest(purpose: .classify, system: "c", messages: []), hints: nil)
        #expect(apple.callCount == 1)
        #expect(routed.modelID(of: local) == "apple.system")
        #expect(table.chargedCost(of: usage, model: routed.modelID(of: local)) == 0)

        let cloud = try await routed.routedTurn(AutopilotModelRequest(purpose: .plan, system: "p", messages: []), hints: nil)
        #expect(streamer.requests.map(\.model) == [.opus])  // the classify turn stayed local
        #expect(routed.modelID(of: cloud) == "claude-opus-5-5")
        #expect(table.chargedCost(of: usage, model: routed.modelID(of: cloud)) == table.cost(of: usage, model: "claude-opus-5-5"))

        let escalated = try await routed.routedTurn(
            AutopilotModelRequest(purpose: .verify, system: "v", messages: [], escalated: true), hints: nil)
        #expect(escalated.provider == .anthropic)
        #expect(routed.modelID(of: escalated) == "claude-sonnet-5-5")
    }

    /// Per-purpose pricing (the engine's `ModelIdentifying` path) never reports a local id, so a
    /// cloud turn can never be priced at $0 by a local turn of the same purpose.
    @Test func perPurposePricingNeverReportsALocalID() async throws {
        let live = LiveAutopilotModel(client: FakeStreamer([]))
        let apple = LocalStub(.appleSystem, tier: .small)
        let routed = RoutedAutopilotModel(cloud: live, locals: [apple], context: { ModelRoutingContext(setting: .onThisMac) })
        _ = try await routed.turn(AutopilotModelRequest(purpose: .classify, system: "c", messages: []))
        #expect(apple.callCount == 1)
        let identifying: any ModelIdentifying = routed
        #expect(identifying.modelID(for: .classify, escalated: false) == "claude-haiku-5-5")
        #expect(identifying.modelID(for: .verify, escalated: true) == "claude-sonnet-5-5")
    }

    @Test func routedWithoutCloudIdentifyingFallsBackToDefaults() {
        let routed = RoutedAutopilotModel(cloud: nil)
        let identifying: any ModelIdentifying = routed
        #expect(identifying.modelID(for: .bind, escalated: false) == "claude-haiku-5-5")
    }
}
