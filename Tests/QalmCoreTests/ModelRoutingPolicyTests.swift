import Foundation
import Testing
@testable import QalmCore

// Contract r4 (on-device agent PRD 4.2, 4.3): ModelRoutingPolicy, table-tested rule by rule.

private func caps(_ tier: ModelTier, offline: Bool = true, purposes: Set<AutopilotModelRequest.Purpose>? = nil)
    -> ModelCapabilities {
    ModelCapabilities(tier: tier, contextTokens: 4_096, maxOutputTokens: 1_024, schemaSupport: .guided,
                      singlePassToolCalls: false, runtimeEnums: true, acceptsImages: false, reusesPrefix: false,
                      offline: offline, residentBytes: 0, servedPurposes: purposes)
}

private let appleID: ModelProviderID = .appleSystem
private let mainID: ModelProviderID = "llama.granite-4.1-3b"
private let largeID: ModelProviderID = "llama.qwen3.5-9b"
private let externalID: ModelProviderID = "external.ollama"

private func appleSnap(_ a: ModelAvailability = .ready) -> ModelProviderSnapshot {
    ModelProviderSnapshot(id: appleID, kind: .local, capabilities: caps(.small), availability: a)
}
private func mainSnap(_ a: ModelAvailability = .ready) -> ModelProviderSnapshot {
    ModelProviderSnapshot(id: mainID, kind: .local, capabilities: caps(.main), availability: a)
}
private func largeSnap(_ a: ModelAvailability = .ready) -> ModelProviderSnapshot {
    ModelProviderSnapshot(id: largeID, kind: .local, capabilities: caps(.large), availability: a)
}
/// An external runtime that claims to be offline.
private func externalSnap(_ a: ModelAvailability = .ready) -> ModelProviderSnapshot {
    ModelProviderSnapshot(id: externalID, kind: .local, capabilities: caps(.main), availability: a)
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
                 confirm: Bool = false, external: Bool = false, escalated: Bool = false, floor: ModelTier? = nil,
                 stage: ModelCallStage? = nil, _ expected: ModelRoutingDecision) -> RoutingCase {
    RoutingCase(label: label,
                input: ModelRoutingInput(purpose: purpose, stage: stage, escalated: escalated, minimumTier: floor,
                                         providers: providers,
                                         context: ModelRoutingContext(setting: setting, offlineOnly: offlineOnly, keyPresent: key,
                                                                      cloudConsent: consent, confirmBeforeWrite: confirm,
                                                                      allowExternalRuntimes: external)),
                expected: expected)
}

private func pick(_ id: ModelProviderID) -> ModelRoutingDecision { .provider(id) }
private func refused(_ purpose: P, _ reason: R) -> ModelRoutingDecision {
    .refused(ModelRoutingRefusal(purpose: purpose, reason: reason))
}
private let consentNeeded: R = .cloudConsentRequired(download: nil)

/// The Claude setting: today's cloud path for every purpose, with no consent and no key check
/// (a missing key surfaces from the call, as today).
private let claudeSettingCases: [RoutingCase] = {
    var cases: [RoutingCase] = []
    for p in P.allCases {
        cases.append(row("Claude, no local, \(p) → cloud", p, [cloudSnap()], setting: .claude, key: false, pick(.anthropic)))
    }
    return cases
}()

private let rule1Cases: [RoutingCase] = claudeSettingCases + [
    row("Claude setting ignores locals", .classify, [appleSnap(), mainSnap(), cloudSnap()], setting: .claude, pick(.anthropic)),
    row("Claude setting needs no consent", .act, [mainSnap(), cloudSnap()], setting: .claude, consent: false, pick(.anthropic)),
    row("cloud first in list still today's path", .plan, [cloudSnap(), appleSnap()], setting: .claude, pick(.anthropic)),
    row("Claude setting, no providers", .act, [], setting: .claude, refused(.act, .claudeNotSetUp)),
    row("Claude setting, only locals", .classify, [appleSnap()], setting: .claude, refused(.classify, .claudeNotSetUp)),
    row("cloud not ready on today's path", .act, [cloudSnap(.unavailable(reason: "Down"))], setting: .claude,
        refused(.act, .unavailable(provider: .anthropic, reason: "Down"))),
]

/// Review blocker: a local setting never reaches the cloud without consent, even with no local
/// provider at all (none registered, or one dropped as misdescribed).
private let noLocalUnderLocalSettingCases: [RoutingCase] = [
    row("offer Claude, no local, no consent", .act, [cloudSnap()], setting: .onThisMacOfferClaude, refused(.act, consentNeeded)),
    row("offer Claude, no local, consent", .act, [cloudSnap()], setting: .onThisMacOfferClaude, consent: true, pick(.anthropic)),
    row("offer Claude, no local, missing key", .act, [cloudSnap()], setting: .onThisMacOfferClaude, key: false, consent: true,
        refused(.act, .missingKey)),
    row("on this Mac, no local", .classify, [cloudSnap()], setting: .onThisMac, refused(.classify, .noLocalModel)),
    row("on this Mac, no local, consent", .classify, [cloudSnap()], setting: .onThisMac, consent: true,
        refused(.classify, .noLocalModel)),
    row("on this Mac, no providers", .act, [], setting: .onThisMac, refused(.act, .noLocalModel)),
    row("offer Claude, no providers", .act, [], setting: .onThisMacOfferClaude, consent: true, refused(.act, .noProvider)),
    row("misdescribed local (not offline), offer Claude", .classify,
        [ModelProviderSnapshot(id: appleID, kind: .local, capabilities: caps(.small, offline: false), availability: .ready), cloudSnap()],
        setting: .onThisMacOfferClaude, refused(.classify, consentNeeded)),
    row("misdescribed local (not offline), on this Mac", .classify,
        [ModelProviderSnapshot(id: appleID, kind: .local, capabilities: caps(.small, offline: false), availability: .ready), cloudSnap()],
        setting: .onThisMac, refused(.classify, .noLocalModel)),
]

private let offlineCases: [RoutingCase] = [
    row("offline only, only cloud", .act, [cloudSnap()], setting: .claude, offlineOnly: true, refused(.act, .offlineOnly)),
    row("offline only, only cloud, consent", .act, [cloudSnap()], setting: .onThisMacOfferClaude, offlineOnly: true, consent: true,
        refused(.act, .offlineOnly)),
    row("offline only, Claude setting, local serves", .classify, [appleSnap(), cloudSnap()], setting: .claude, offlineOnly: true,
        pick(appleID)),
    row("offline only, offer Claude, local can't", .plan, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMacOfferClaude,
        offlineOnly: true, consent: true, refused(.plan, .offlineOnly)),
    // Review item 5: never suggest a download while Offline only is on.
    row("offline only, local needs download", .act, [mainSnap(.needsDownload(bytes: 2_100_000_000)), cloudSnap()],
        setting: .onThisMacOfferClaude, offlineOnly: true, consent: true, refused(.act, .offlineOnly)),
    row("offline only, on this Mac, local needs download", .act, [mainSnap(.needsDownload(bytes: 9))],
        setting: .onThisMac, offlineOnly: true, refused(.act, .offlineOnly)),
    row("offline only, setup still named", .classify, [appleSnap(.needsSetup(reason: "Turn on Apple Intelligence."))],
        setting: .onThisMac, offlineOnly: true,
        refused(.classify, .needsSetup(provider: appleID, reason: "Turn on Apple Intelligence."))),
]

private let externalCases: [RoutingCase] = [
    // Review item 4: external runtimes are development only and never offline.
    row("external ignored by default", .act, [externalSnap(), cloudSnap()], setting: .onThisMac, refused(.act, .noLocalModel)),
    row("external with the development flag", .act, [externalSnap(), cloudSnap()], setting: .onThisMac, external: true,
        pick(externalID)),
    row("external never under offline only", .act, [externalSnap(), cloudSnap()], setting: .onThisMac, offlineOnly: true,
        external: true, refused(.act, .offlineOnly)),
    row("external never under offline only, Claude setting", .act, [externalSnap()], setting: .claude, offlineOnly: true,
        external: true, refused(.act, .offlineOnly)),
    row("built-in local preferred to an external of the same tier", .act, [externalSnap(), mainSnap(), cloudSnap()],
        setting: .onThisMac, external: true, pick(mainID)),
    row("external answers when the built-in can't", .act, [externalSnap(), mainSnap(.needsDownload(bytes: 9)), cloudSnap()],
        setting: .onThisMac, external: true, pick(externalID)),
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
    row("apple never plans, even if it claims to", .plan,
        [ModelProviderSnapshot(id: appleID, kind: .local, capabilities: caps(.small, purposes: Set(P.allCases)), availability: .ready)],
        setting: .onThisMac, refused(.plan, .localOnly)),
    row("apple never induces", .induce, [appleSnap(), cloudSnap()], setting: .onThisMac, refused(.induce, .localOnly)),
    row("apple act without confirm", .act, [appleSnap(), cloudSnap()], setting: .onThisMac, refused(.act, .localOnly)),
    row("apple act with confirm", .act, [appleSnap(), cloudSnap()], setting: .onThisMac, confirm: true, pick(appleID)),
    // Main tier: act and read, and (review item 2) classify, bind and verify.
    row("main act", .act, [mainSnap(), cloudSnap()], setting: .onThisMac, pick(mainID)),
    row("main read", .read, [mainSnap(), cloudSnap()], setting: .onThisMac, pick(mainID)),
    row("main classifies", .classify, [mainSnap(), cloudSnap()], setting: .onThisMac, pick(mainID)),
    row("main binds", .bind, [mainSnap(), cloudSnap()], setting: .onThisMac, pick(mainID)),
    row("main verifies", .verify, [mainSnap(), cloudSnap()], setting: .onThisMac, pick(mainID)),
    row("main does not plan by default", .plan, [mainSnap(), cloudSnap()], setting: .onThisMac, refused(.plan, .localOnly)),
    row("main plans behind a gate (servedPurposes)", .plan,
        [ModelProviderSnapshot(id: mainID, kind: .local, capabilities: caps(.main, purposes: [.act, .read, .plan]), availability: .ready)],
        setting: .onThisMac, pick(mainID)),
    row("main does not induce", .induce, [mainSnap(), cloudSnap()], setting: .onThisMac, refused(.induce, .localOnly)),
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

/// Review item 3b: the two-stage call routes by stage (OD2: choose on Apple, fill on main).
private let stageCases: [RoutingCase] = [
    row("choose goes to apple without confirm", .act, [appleSnap(), mainSnap()], setting: .onThisMac, stage: .choose, pick(appleID)),
    row("fill goes to main without confirm", .act, [appleSnap(), mainSnap()], setting: .onThisMac, stage: .fill, pick(mainID)),
    row("fill goes to apple with confirm", .act, [appleSnap(), mainSnap()], setting: .onThisMac, confirm: true, stage: .fill,
        pick(appleID)),
    row("single pass is not apple's, even with confirm", .act, [appleSnap(), mainSnap()], setting: .onThisMac, confirm: true,
        stage: .single, pick(mainID)),
    row("stage ignored for other purposes", .classify, [appleSnap()], setting: .onThisMac, stage: .single, pick(appleID)),
]

private let ladderCases: [RoutingCase] = [
    // Rungs only go up: a floor never routes below itself.
    row("floor main skips apple", .read, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMac, floor: .main, pick(mainID)),
    row("floor large skips main", .act, [mainSnap(), largeSnap(), cloudSnap()], setting: .onThisMac, floor: .large, pick(largeID)),
    row("floor above all locals, local only", .read, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMac, floor: .large,
        refused(.read, .localOnly)),
    row("floor frontier needs consent", .read, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMacOfferClaude,
        floor: .frontier, refused(.read, consentNeeded)),
    row("floor frontier with consent", .read, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMacOfferClaude,
        consent: true, floor: .frontier, pick(.anthropic)),
    // Review item 2: an escalated verify can stay on this Mac.
    row("escalated verify stays local on main", .verify, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMacOfferClaude,
        consent: true, escalated: true, pick(mainID)),
    row("escalated verify, apple only, needs consent", .verify, [appleSnap(), cloudSnap()], setting: .onThisMacOfferClaude,
        escalated: true, refused(.verify, consentNeeded)),
    row("escalated read goes to main", .read, [appleSnap(), mainSnap(), cloudSnap()], setting: .onThisMac, escalated: true,
        pick(mainID)),
]

private let cloudCases: [RoutingCase] = [
    // The cloud from a local setting only with per-task consent.
    row("offer Claude, no consent", .plan, [appleSnap(), cloudSnap()], setting: .onThisMacOfferClaude, refused(.plan, consentNeeded)),
    row("offer Claude, consent", .plan, [appleSnap(), cloudSnap()], setting: .onThisMacOfferClaude, consent: true, pick(.anthropic)),
    row("offer Claude, consent revoked", .plan, [appleSnap(), cloudSnap()], setting: .onThisMacOfferClaude, consent: false,
        refused(.plan, consentNeeded)),
    row("offer Claude, local serves, consent unused", .classify, [appleSnap(), cloudSnap()], setting: .onThisMacOfferClaude,
        consent: true, pick(appleID)),
    row("on this Mac never offers Claude, even with consent", .plan, [appleSnap(), cloudSnap()], setting: .onThisMac, consent: true,
        refused(.plan, .localOnly)),
    row("offer Claude, missing key", .plan, [appleSnap(), cloudSnap()], setting: .onThisMacOfferClaude, key: false, consent: true,
        refused(.plan, .missingKey)),
    row("offer Claude, no cloud provider", .plan, [appleSnap()], setting: .onThisMacOfferClaude, consent: true,
        refused(.plan, .claudeNotSetUp)),
    row("offer Claude, cloud unavailable", .plan, [appleSnap(), cloudSnap(.unavailable(reason: "Down"))],
        setting: .onThisMacOfferClaude, consent: true, refused(.plan, .unavailable(provider: .anthropic, reason: "Down"))),
    // Nit: the consent prompt names the keyless download first.
    row("offer Claude, local downloadable, no consent: ask, naming the download", .act,
        [mainSnap(.needsDownload(bytes: 5)), cloudSnap()], setting: .onThisMacOfferClaude,
        refused(.act, .cloudConsentRequired(download: ModelDownloadOffer(provider: mainID, bytes: 5)))),
]

private let availabilityCases: [RoutingCase] = [
    row("all unavailable, local only", .act,
        [appleSnap(.unavailable(reason: "Off")), mainSnap(.unavailable(reason: "No memory headroom")), cloudSnap()],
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
    @Test(arguments: rule1Cases) func claudeSettingIsTodaysCloudPath(_ c: RoutingCase) {
        #expect(ModelRoutingPolicy().route(c.input) == c.expected)
    }

    @Test(arguments: noLocalUnderLocalSettingCases) func localSettingNeverReachesTheCloudSilently(_ c: RoutingCase) {
        #expect(ModelRoutingPolicy().route(c.input) == c.expected)
    }

    @Test(arguments: offlineCases) func offlineOnlyNeverPicksAnOnlineProvider(_ c: RoutingCase) {
        #expect(ModelRoutingPolicy().route(c.input) == c.expected)
    }

    @Test(arguments: externalCases) func externalRuntimesAreDevelopmentOnly(_ c: RoutingCase) {
        #expect(ModelRoutingPolicy().route(c.input) == c.expected)
    }

    @Test(arguments: tierCases) func tiersServeTheirPurposes(_ c: RoutingCase) {
        #expect(ModelRoutingPolicy().route(c.input) == c.expected)
    }

    @Test(arguments: stageCases) func stagesRouteTheTwoStageCall(_ c: RoutingCase) {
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

    /// Exhaustive: whatever the input, a local setting never picks the cloud without consent and
    /// a key, On this Mac never picks it at all, Offline only never picks a provider that is not
    /// offline, and external runtimes answer only behind the development flag.
    @Test func invariantsHoldOverEveryCombination() {
        let sets: [[ModelProviderSnapshot]] = [
            [], [cloudSnap()], [appleSnap(), cloudSnap()], [mainSnap(), cloudSnap()],
            [appleSnap(), mainSnap(), largeSnap(), cloudSnap()],
            [appleSnap(.needsDownload(bytes: 1)), mainSnap(.unavailable(reason: "x")), cloudSnap()], [appleSnap(), mainSnap()],
            [externalSnap(), cloudSnap()], [externalSnap(), appleSnap()],
            [ModelProviderSnapshot(id: mainID, kind: .local, capabilities: caps(.main, offline: false), availability: .ready), cloudSnap()],
        ]
        let policy = ModelRoutingPolicy()
        let floors: [ModelTier?] = [nil] + ModelTier.allCases.map { $0 }
        let stages: [ModelCallStage?] = [nil] + ModelCallStage.allCases.map { $0 }
        for providers in sets {
            for p in P.allCases {
                for s in ModelLocationSetting.allCases {
                    for bits in 0..<64 {
                        for floor in floors {
                            for stage in stages {
                                let context = ModelRoutingContext(setting: s, offlineOnly: bits & 1 != 0, keyPresent: bits & 2 != 0,
                                                                  cloudConsent: bits & 4 != 0, confirmBeforeWrite: bits & 8 != 0,
                                                                  allowExternalRuntimes: bits & 32 != 0)
                                let input = ModelRoutingInput(purpose: p, stage: stage, escalated: bits & 16 != 0,
                                                              minimumTier: floor, providers: providers, context: context)
                                guard case .provider(let id) = policy.route(input) else { continue }
                                guard let chosen = providers.first(where: { $0.id == id }) else {
                                    Issue.record("picked an unknown provider \(id)")
                                    continue
                                }
                                #expect(chosen.availability == .ready)
                                if context.offlineOnly { #expect(chosen.isOffline) }
                                if chosen.id.isExternal { #expect(context.allowExternalRuntimes && !context.offlineOnly) }
                                if chosen.kind == .cloud, s != .claude { #expect(context.cloudConsent && context.keyPresent) }
                                if s == .onThisMac { #expect(chosen.kind == .local) }
                                if chosen.kind == .local { #expect(chosen.isOffline || chosen.id.isExternal) }
                                if chosen.kind == .local, let floor { #expect(chosen.capabilities.tier >= floor) }
                                if chosen.capabilities.tier == .small { #expect(p != .plan && p != .induce) }
                                if chosen.capabilities.tier == .small, p == .act, stage != .choose {
                                    #expect(context.confirmBeforeWrite)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func refusalsSpeakPlainWords() {
        let all: [R] = [.noProvider, .claudeNotSetUp, .noLocalModel, .offlineOnly, .localOnly,
                        .needsDownload(provider: mainID, bytes: 2_100_000_000),
                        .needsSetup(provider: appleID, reason: "Turn on Apple Intelligence."),
                        .unavailable(provider: mainID, reason: "Not enough free memory."), .missingKey,
                        .cloudConsentRequired(download: nil),
                        .cloudConsentRequired(download: ModelDownloadOffer(provider: mainID, bytes: 2_100_000_000)),
                        .noLargerModel(reason: "Too hard.")]
        for reason in all {
            let message = ModelRoutingRefusal(purpose: .act, reason: reason).message
            #expect(!message.isEmpty)
            #expect(!message.contains("ModelRouting"))
        }
        func message(_ r: R) -> String { ModelRoutingRefusal(purpose: .act, reason: r).message }
        #expect(message(.needsDownload(provider: mainID, bytes: 2_100_000_000)).contains("2.1 GB"))
        #expect(!message(.offlineOnly).lowercased().contains("download"))
        #expect(!message(.claudeNotSetUp).contains("on this Mac"))
        let offer = message(.cloudConsentRequired(download: ModelDownloadOffer(provider: mainID, bytes: 2_100_000_000)))
        #expect(offer.contains("2.1 GB"))
        if let downloadAt = offer.range(of: "download"), let claudeAt = offer.range(of: "Claude") {
            #expect(downloadAt.lowerBound < claudeAt.lowerBound)
        } else {
            Issue.record("the consent prompt names neither the download nor Claude: \(offer)")
        }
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
        #expect(ModelProviderID("external.ollama").isExternal)
        #expect(!ModelProviderID("llama.x").isExternal)
        #expect(!ModelProviderID("external").isExternal)
        #expect(!ModelProviderID.anthropic.isLocal)
        #expect(!ModelProviderID("claude-opus-5-5").isLocal)
        #expect(!ModelProviderID("llama").isLocal)
        #expect(!ModelProviderID("llama.").isLocal)
        #expect(!ModelProviderID("").isLocal)
        #expect(!ModelProviderID("cloud.llama.x").isLocal)
    }

    @Test func externalSnapshotsAreNeverOffline() {
        #expect(!ModelProviderSnapshot(id: "external.ollama", kind: .local, capabilities: caps(.main), availability: .ready).isOffline)
        #expect(ModelProviderSnapshot(id: mainID, kind: .local, capabilities: caps(.main), availability: .ready).isOffline)
    }

    @Test func tierDefaults() {
        #expect(caps(.small).servedPurposes == [.classify, .bind, .read, .verify, .act])
        #expect(caps(.small).actRequiresConfirm)
        #expect(caps(.small).callStages == [.choose, .fill])
        #expect(caps(.main).servedPurposes == [.classify, .bind, .read, .verify, .act])
        #expect(!caps(.main).actRequiresConfirm)
        #expect(caps(.large).servedPurposes.contains(.plan))
        #expect(ModelCapabilities.anthropicFrontier.servedPurposes == Set(P.allCases))
        #expect(ModelCapabilities.anthropicFrontier.callStages == Set(ModelCallStage.allCases))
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
        #expect(!c.actRequiresConfirm)
        #expect(c.maxOutputTokens == 64_000)
        #expect(c.fitsLoadedModelBudget)
        #expect(ModelCapabilities.loadedModelBudgetBytes == 4_000_000_000)
    }

    @Test func providerIDRoundTrips() throws {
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
