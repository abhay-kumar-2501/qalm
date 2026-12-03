import Foundation
import Testing
@testable import QalmCore

// Contract r4 (on-device agent PRD 4.2, 4.3): ModelRoutingPolicy, table-tested rule by rule.

private func caps(_ tier: ModelTier, offline: Bool = true) -> ModelCapabilities {
    ModelCapabilities(tier: tier, contextTokens: 4_096, maxOutputTokens: 1_024, schemaSupport: .guided,
                      singlePassToolCalls: false, runtimeEnums: true, acceptsImages: false, reusesPrefix: false,
                      offline: offline, residentBytes: 0)
}

private let appleID: ModelProviderID = .appleSystem
private let mainID: ModelProviderID = "llama.granite-4.1-3b"
private let largeID: ModelProviderID = "llama.qwen3.5-9b"

private func appleSnap(_ a: ModelAvailability = .ready) -> ModelProviderSnapshot {
    ModelProviderSnapshot(id: appleID, kind: .local, capabilities: caps(.small), availability: a)
}
private func mainSnap(_ a: ModelAvailability = .ready) -> ModelProviderSnapshot {
    ModelProviderSnapshot(id: mainID, kind: .local, capabilities: caps(.main), availability: a)
}
private func largeSnap(_ a: ModelAvailability = .ready) -> ModelProviderSnapshot {
    ModelProviderSnapshot(id: largeID, kind: .local, capabilities: caps(.large), availability: a)
}
private func cloudSnap(_ a: ModelAvailability = .ready) -> ModelProviderSnapshot {
    ModelProviderSnapshot(id: .anthropic, kind: .cloud, capabilities: .anthropicFrontier, availability: a)
}

private typealias P = AutopilotModelRequest.Purpose
private typealias R = ModelRoutingRefusal.Reason

/// One row: input, expected answer, and a label for the test report.
struct RoutingCase: Sendable, CustomTestStringConvertible {
    let label: String
    let input: ModelRoutingInput
    let expected: ModelRoutingDecision
    var testDescription: String { label }
}

private func row(_ label: String, _ purpose: P, _ providers: [ModelProviderSnapshot],
                 setting: ModelLocationSetting, offlineOnly: Bool = false, key: Bool = true, consent: Bool = false,
                 confirm: Bool = false, escalated: Bool = false, floor: ModelTier? = nil,
                 _ expected: ModelRoutingDecision) -> RoutingCase {
    RoutingCase(label: label,
                input: ModelRoutingInput(purpose: purpose, escalated: escalated, minimumTier: floor, providers: providers,
                                         context: ModelRoutingContext(setting: setting, offlineOnly: offlineOnly, keyPresent: key,
                                                                      cloudConsent: consent, confirmBeforeWrite: confirm)),
                expected: expected)
}

private func pick(_ id: ModelProviderID) -> ModelRoutingDecision { .provider(id) }
private func refused(_ purpose: P, _ reason: R) -> ModelRoutingDecision {
    .refused(ModelRoutingRefusal(purpose: purpose, reason: reason))
}

/// No local provider enabled: today's cloud path for every purpose and setting, with no consent
/// and no key check (a missing key surfaces from the call, as today).
private let noLocalCases: [RoutingCase] = {
    var cases: [RoutingCase] = []
    for p in P.allCases {
        for s in ModelLocationSetting.allCases {
            cases.append(row("no local, \(s), \(p) → cloud", p, [cloudSnap()], setting: s, key: false, pick(.anthropic)))
        }
    }
    return cases
}()

private let rule1Cases: [RoutingCase] = noLocalCases + [
    row("Claude setting ignores locals", .classify, [appleSnap(), mainSnap(), cloudSnap()], setting: .claude, pick(.anthropic)),
    row("Claude setting needs no consent", .act, [mainSnap(), cloudSnap()], setting: .claude, consent: false, pick(.anthropic)),
    row("cloud first in list still today's path", .plan, [cloudSnap(), appleSnap()], setting: .claude, pick(.anthropic)),
    row("no providers at all", .act, [], setting: .claude, refused(.act, .noProvider)),
    row("no providers, local setting", .act, [], setting: .onThisMac, refused(.act, .noProvider)),
    row("cloud not ready on today's path", .act, [cloudSnap(.unavailable(reason: "Down"))], setting: .claude,
        refused(.act, .unavailable(provider: .anthropic, reason: "Down"))),
    row("misdescribed local (not offline) is ignored", .classify,
        [ModelProviderSnapshot(id: appleID, kind: .local, capabilities: caps(.small, offline: false), availability: .ready), cloudSnap()],
        setting: .onThisMac, pick(.anthropic)),
]

private let offlineCases: [RoutingCase] = [
    row("offline only, only cloud", .act, [cloudSnap()], setting: .claude, offlineOnly: true, refused(.act, .offlineOnly)),
    row("offline only, only cloud, consent", .act, [cloudSnap()], setting: .onThisMacOfferClaude, offlineOnly: true, consent: true,
        refused(.act, .offlineOnly)),
    row("offline only, Claude setting, local serves", .classify, [appleSnap(), cloudSnap()], setting: .claude, offlineOnly: true,
        pick(appleID)),
    row("offline only, offer Claude, local can't", .plan, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMacOfferClaude,
        offlineOnly: true, consent: true, refused(.plan, .offlineOnly)),
    row("offline only, local needs download", .act, [mainSnap(.needsDownload(bytes: 2_100_000_000)), cloudSnap()],
        setting: .onThisMacOfferClaude, offlineOnly: true, consent: true,
        refused(.act, .needsDownload(provider: mainID, bytes: 2_100_000_000))),
]

private let tierCases: [RoutingCase] = [
    // Apple tier: classify, bind, read, verify; never plan; act only with a confirm line.
    row("apple classify", .classify, [appleSnap(), cloudSnap()], setting: .onThisMac, pick(appleID)),
    row("apple bind", .bind, [appleSnap(), cloudSnap()], setting: .onThisMac, pick(appleID)),
    row("apple read", .read, [appleSnap(), cloudSnap()], setting: .onThisMac, pick(appleID)),
    row("apple verify", .verify, [appleSnap(), cloudSnap()], setting: .onThisMac, pick(appleID)),
    row("apple never plans", .plan, [appleSnap(), cloudSnap()], setting: .onThisMac, refused(.plan, .localOnly)),
    row("apple never plans, even with confirm", .plan, [appleSnap(), cloudSnap()], setting: .onThisMac, confirm: true,
        refused(.plan, .localOnly)),
    row("apple never induces", .induce, [appleSnap(), cloudSnap()], setting: .onThisMac, refused(.induce, .localOnly)),
    row("apple act without confirm", .act, [appleSnap(), cloudSnap()], setting: .onThisMac, refused(.act, .localOnly)),
    row("apple act with confirm", .act, [appleSnap(), cloudSnap()], setting: .onThisMac, confirm: true, pick(appleID)),
    // Main tier: act and read.
    row("main act", .act, [mainSnap(), cloudSnap()], setting: .onThisMac, pick(mainID)),
    row("main read", .read, [mainSnap(), cloudSnap()], setting: .onThisMac, pick(mainID)),
    row("main does not classify", .classify, [mainSnap(), cloudSnap()], setting: .onThisMac, refused(.classify, .localOnly)),
    row("main does not plan", .plan, [mainSnap(), cloudSnap()], setting: .onThisMac, refused(.plan, .localOnly)),
    // Large tier: plans too.
    row("large plans", .plan, [appleSnap(), mainSnap(), largeSnap(), cloudSnap()], setting: .onThisMac, pick(largeID)),
    // Lowest serving tier wins.
    row("read goes to apple before main", .read, [mainSnap(), appleSnap(), cloudSnap()], setting: .onThisMac, pick(appleID)),
    row("act goes to main when apple can't write", .act, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMac, pick(mainID)),
    row("act with confirm goes to apple first", .act, [mainSnap(), appleSnap(), cloudSnap()], setting: .onThisMac, confirm: true,
        pick(appleID)),
    row("act skips a not-ready main for large", .act, [mainSnap(.needsDownload(bytes: 1)), largeSnap(), cloudSnap()],
        setting: .onThisMac, pick(largeID)),
    row("ties keep the given order", .act,
        [ModelProviderSnapshot(id: "llama.b", kind: .local, capabilities: caps(.main), availability: .ready), mainSnap(), cloudSnap()],
        setting: .onThisMac, pick("llama.b")),
]

private let ladderCases: [RoutingCase] = [
    // Rungs only go up: a floor never routes below itself.
    row("floor main skips apple", .read, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMac, floor: .main, pick(mainID)),
    row("floor large skips main", .act, [mainSnap(), largeSnap(), cloudSnap()], setting: .onThisMac, floor: .large, pick(largeID)),
    row("floor above all locals, local only", .read, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMac, floor: .large,
        refused(.read, .localOnly)),
    row("floor frontier needs consent", .read, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMacOfferClaude, floor: .frontier,
        refused(.read, .cloudConsentRequired)),
    row("floor frontier with consent", .read, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMacOfferClaude,
        consent: true, floor: .frontier, pick(.anthropic)),
    row("escalated verify skips apple", .verify, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMacOfferClaude,
        consent: true, escalated: true, pick(.anthropic)),
    row("escalated read goes to main", .read, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMac, escalated: true, pick(mainID)),
]

private let cloudCases: [RoutingCase] = [
    // The cloud from a local setting only with per-task consent.
    row("offer Claude, no consent", .plan, [appleSnap(), cloudSnap()], setting: .onThisMacOfferClaude, refused(.plan, .cloudConsentRequired)),
    row("offer Claude, consent", .plan, [appleSnap(), cloudSnap()], setting: .onThisMacOfferClaude, consent: true, pick(.anthropic)),
    row("offer Claude, consent revoked", .plan, [appleSnap(), cloudSnap()], setting: .onThisMacOfferClaude, consent: false,
        refused(.plan, .cloudConsentRequired)),
    row("offer Claude, local serves, consent unused", .classify, [appleSnap(), cloudSnap()], setting: .onThisMacOfferClaude,
        consent: true, pick(appleID)),
    row("on this Mac never offers Claude, even with consent", .plan, [appleSnap(), cloudSnap()], setting: .onThisMac, consent: true,
        refused(.plan, .localOnly)),
    row("offer Claude, missing key", .plan, [appleSnap(), cloudSnap()], setting: .onThisMacOfferClaude, key: false, consent: true,
        refused(.plan, .missingKey)),
    row("offer Claude, no cloud provider", .plan, [appleSnap()], setting: .onThisMacOfferClaude, consent: true,
        refused(.plan, .noProvider)),
    row("offer Claude, cloud unavailable", .plan, [appleSnap(), cloudSnap(.unavailable(reason: "Down"))], setting: .onThisMacOfferClaude,
        consent: true, refused(.plan, .unavailable(provider: .anthropic, reason: "Down"))),
    row("offer Claude, local downloadable, no consent: ask consent", .act, [mainSnap(.needsDownload(bytes: 5)), cloudSnap()],
        setting: .onThisMacOfferClaude, refused(.act, .cloudConsentRequired)),
]

private let availabilityCases: [RoutingCase] = [
    row("all unavailable, local only", .act, [appleSnap(.unavailable(reason: "Off")), mainSnap(.unavailable(reason: "No memory headroom")), cloudSnap()],
        setting: .onThisMac, refused(.act, .unavailable(provider: mainID, reason: "No memory headroom"))),
    row("all unavailable, offer Claude without key", .read,
        [appleSnap(.unavailable(reason: "Off")), mainSnap(.unavailable(reason: "Busy")), cloudSnap(.unavailable(reason: "Down"))],
        setting: .onThisMacOfferClaude, key: false, consent: true, refused(.read, .unavailable(provider: appleID, reason: "Off"))),
    row("needs download", .act, [mainSnap(.needsDownload(bytes: 2_100_000_000)), cloudSnap()], setting: .onThisMac,
        refused(.act, .needsDownload(provider: mainID, bytes: 2_100_000_000))),
    row("needs setup", .classify, [appleSnap(.needsSetup(reason: "Turn on Apple Intelligence.")), cloudSnap()], setting: .onThisMac,
        refused(.classify, .needsSetup(provider: appleID, reason: "Turn on Apple Intelligence."))),
    row("download before setup", .read, [appleSnap(.needsSetup(reason: "x")), mainSnap(.needsDownload(bytes: 9)), cloudSnap()],
        setting: .onThisMac, refused(.read, .needsDownload(provider: mainID, bytes: 9))),
    row("download of a model that would not serve is not offered", .plan, [mainSnap(.needsDownload(bytes: 9)), cloudSnap()],
        setting: .onThisMac, refused(.plan, .localOnly)),
    row("needs download, consent given: cloud", .act, [mainSnap(.needsDownload(bytes: 9)), cloudSnap()],
        setting: .onThisMacOfferClaude, consent: true, pick(.anthropic)),
]

@Suite struct ModelRoutingPolicyTests {
    @Test(arguments: rule1Cases) func todaysCloudPath(_ c: RoutingCase) {
        #expect(ModelRoutingPolicy().route(c.input) == c.expected)
    }

    @Test(arguments: offlineCases) func offlineOnlyNeverPicksAnOnlineProvider(_ c: RoutingCase) {
        #expect(ModelRoutingPolicy().route(c.input) == c.expected)
    }

    @Test(arguments: tierCases) func tiersServeTheirPurposes(_ c: RoutingCase) {
        #expect(ModelRoutingPolicy().route(c.input) == c.expected)
    }

    @Test(arguments: ladderCases) func rungsOnlyGoUp(_ c: RoutingCase) {
        #expect(ModelRoutingPolicy().route(c.input) == c.expected)
    }

    @Test(arguments: cloudCases) func cloudOnlyWithConsent(_ c: RoutingCase) {
        #expect(ModelRoutingPolicy().route(c.input) == c.expected)
    }

    @Test(arguments: availabilityCases) func availabilityRefusals(_ c: RoutingCase) {
        #expect(ModelRoutingPolicy().route(c.input) == c.expected)
    }

    /// Exhaustive: whatever the input, offline only never picks a provider that is not offline,
    /// and a cloud pick from a local setting always had consent.
    @Test func invariantsHoldOverEveryCombination() {
        let sets: [[ModelProviderSnapshot]] = [
            [], [cloudSnap()], [appleSnap(), cloudSnap()], [mainSnap(), cloudSnap()], [appleSnap(), mainSnap(), largeSnap(), cloudSnap()],
            [appleSnap(.needsDownload(bytes: 1)), mainSnap(.unavailable(reason: "x")), cloudSnap()], [appleSnap(), mainSnap()],
        ]
        let policy = ModelRoutingPolicy()
        let floors: [ModelTier?] = [nil] + ModelTier.allCases.map { $0 }
        for providers in sets {
            for p in P.allCases {
                for s in ModelLocationSetting.allCases {
                    for bits in 0..<32 {
                        for floor in floors {
                            let context = ModelRoutingContext(setting: s, offlineOnly: bits & 1 != 0, keyPresent: bits & 2 != 0,
                                                              cloudConsent: bits & 4 != 0, confirmBeforeWrite: bits & 8 != 0)
                            let input = ModelRoutingInput(purpose: p, escalated: bits & 16 != 0, minimumTier: floor,
                                                          providers: providers, context: context)
                            guard case .provider(let id) = policy.route(input) else { continue }
                            let chosen = providers.first { $0.id == id }
                            #expect(chosen != nil)
                            #expect(chosen?.availability == .ready)
                            if context.offlineOnly { #expect(chosen?.capabilities.offline == true) }
                            let hasLocal = providers.contains { $0.kind == .local }
                            if chosen?.kind == .cloud, hasLocal, s != .claude { #expect(context.cloudConsent && context.keyPresent) }
                            if s == .onThisMac, hasLocal { #expect(chosen?.kind == .local) }
                            if chosen?.kind == .local, let floor { #expect(chosen!.capabilities.tier >= floor) }
                            if chosen?.id == appleID { #expect(p != .plan && p != .induce) }
                            if chosen?.id == appleID, p == .act { #expect(context.confirmBeforeWrite) }
                        }
                    }
                }
            }
        }
    }

    @Test func refusalsSpeakPlainWords() {
        let all: [R] = [.noProvider, .offlineOnly, .localOnly, .needsDownload(provider: mainID, bytes: 2_100_000_000),
                        .needsSetup(provider: appleID, reason: "Turn on Apple Intelligence."),
                        .unavailable(provider: mainID, reason: "Not enough free memory."), .missingKey, .cloudConsentRequired]
        for reason in all {
            let message = ModelRoutingRefusal(purpose: .act, reason: reason).message
            #expect(!message.isEmpty)
            #expect(!message.contains("ModelRouting"))
        }
        #expect(ModelRoutingRefusal(purpose: .act, reason: .needsDownload(provider: mainID, bytes: 2_100_000_000)).message
            .contains("2.1 GB"))
        #expect(AutopilotProviderError.providerUnavailable(ModelRoutingRefusal(purpose: .act, reason: .missingKey)).userMessage
            == "This needs Claude. Add an Anthropic API key in Settings.")
    }
}

@Suite struct ContractR4Tests {
    @Test func tiersClimbInOrder() {
        #expect(ModelTier.allCases == [.small, .main, .large, .frontier])
        #expect(ModelTier.small < .main && .main < .large && .large < .frontier)
        #expect(ModelTier.small.next == .main)
        #expect(ModelTier.large.next == .frontier)
        #expect(ModelTier.frontier.next == nil)
    }

    @Test func localIDs() {
        #expect(ModelProviderID.appleSystem.isLocal)
        #expect(ModelProviderID("llama.granite-4.1-3b").isLocal)
        #expect(ModelProviderID("external.ollama").isLocal)
        #expect(!ModelProviderID.anthropic.isLocal)
        #expect(!ModelProviderID("claude-opus-5-5").isLocal)
        #expect(!ModelProviderID("llama").isLocal)
        #expect(!ModelProviderID("llama.").isLocal)
        #expect(!ModelProviderID("").isLocal)
        #expect(!ModelProviderID("cloud.llama.x").isLocal)
    }

    @Test func localModelsAreFreeAndCloudPricesAreUnchanged() {
        let table = AutopilotPriceTable.defaults
        let usage = Usage(inputTokens: 1_000_000, outputTokens: 1_000_000)
        #expect(table.chargedCost(of: usage, model: "apple.system") == 0)
        #expect(table.chargedCost(of: usage, model: "llama.qwen3.5-4b") == 0)
        for model in ClaudeModel.allCases {
            #expect(table.chargedCost(of: usage, model: model.rawValue) == table.cost(of: usage, model: model.rawValue))
        }
        // Unknown ids still price as the default model: nothing unrecognised looks free.
        #expect(table.chargedCost(of: usage, model: "mystery") == table.cost(of: usage, model: ClaudeModel.opus.rawValue))
        #expect(table.chargedCost(of: usage, model: "llama") > 0)
    }

    @Test func frontierCapabilities() {
        let c = ModelCapabilities.anthropicFrontier
        #expect(c.tier == .frontier)
        #expect(!c.offline)
        #expect(c.maxOutputTokens == 64_000)
        #expect(c.fitsLoadedModelBudget)
        #expect(ModelCapabilities.loadedModelBudgetBytes == 4_000_000_000)
    }

    @Test func capabilitiesRoundTrip() throws {
        let c = ModelCapabilities.anthropicFrontier
        #expect(try JSONDecoder().decode(ModelCapabilities.self, from: JSONEncoder().encode(c)) == c)
        let id = ModelProviderID.appleSystem
        let encoded = try JSONEncoder().encode(id)
        #expect(try JSONDecoder().decode(ModelProviderID.self, from: encoded) == id)
        #expect(String(decoding: encoded, as: UTF8.self) == "\"apple.system\"")
    }

    @Test func tokenEstimateNeverUndercountsPlainText() {
        let text = String(repeating: "word ", count: 300)  // 1,500 bytes
        let request = AutopilotModelRequest(purpose: .read, system: text, messages: [])
        #expect(ModelTokenEstimate.conservative(request) == 500)
        let empty = AutopilotModelRequest(purpose: .read, system: "", messages: [])
        #expect(ModelTokenEstimate.conservative(empty) == 0)
        let bigger = AutopilotModelRequest(purpose: .act, system: text, messages: [["role": "user", "content": "hi"]],
                                           tools: [["name": "t"]], outputSchema: ["type": "object"])
        #expect(ModelTokenEstimate.conservative(bigger) > 500)
    }
}
