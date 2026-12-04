import Foundation
import QalmCore
import Testing
@testable import QalmAutopilot

// MARK: - Fixtures (PRD 8.1, 8.2, 8.3)

enum GrantFixtures {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let desktop = URL(fileURLWithPath: "/Users/test/Desktop", isDirectory: true)

    static func grant(_ actionClass: ActionClass, _ target: AutonomyGrant.Target, id: String = "g1",
                      _ constraints: AutonomyGrant.Constraints = .init()) -> AutonomyGrant {
        AutonomyGrant(id: id, actionClass: actionClass, target: target, constraints: constraints, createdAt: now, origin: "test")
    }

    static func trashGrant(id: String = "g1", _ constraints: AutonomyGrant.Constraints = .init()) -> AutonomyGrant {
        grant(.deleteTrash, .folder(desktop), id: id, constraints)
    }

    static func trashRequest(_ names: [String] = ["a.pdf"], ages: [Double?]? = nil) -> GrantRequest {
        GrantRequest(actionClass: .deleteTrash, paths: names.map { desktop.appendingPathComponent($0) },
                     itemCount: names.count, ageDays: ages ?? names.map { _ in 30 })
    }

    static func mailRequest(_ recipients: [String], attachments: [String] = [], reply: Bool = false) -> GrantRequest {
        GrantRequest(actionClass: .sendEmail, apps: ["com.apple.mail"], recipients: recipients, attachments: attachments,
                     replyToSender: reply)
    }

    static func context(_ level: AutonomyLevel = .useGrants, tainted: [String] = [], injection: Bool = false,
                        entry: AutopilotSubmission.Entry = .commandBar, ruleOfTwo: Bool = false,
                        items: [String: Int] = [:], uses: [String: Int] = [:], contacts: Set<String> = []) -> GrantContext {
        GrantContext(autonomy: level, taintedValues: tainted, injectionConfirmed: injection, entry: entry, ruleOfTwo: ruleOfTwo,
                     itemsThisTask: items, usesToday: { uses[$0] ?? 0 }, isContact: { contacts.contains($0.lowercased()) }, now: now)
    }

    static func decide(_ request: GrantRequest, _ grants: [AutonomyGrant], _ context: GrantContext = context(),
                       vetoes: [any GrantVeto] = GrantMatcher.defaultVetoes) -> GrantDecision {
        GrantMatcher.decide(request, grants: grants, context: context, vetoes: vetoes)
    }

    static func skippedReasons(_ decision: GrantDecision) -> [String]? {
        if case .skipped(let why) = decision { why } else { nil }
    }
}

private typealias F = GrantFixtures

// MARK: - Autonomy levels in the gate (PRD 8.1)

@Suite struct AutonomyGateTests {
    let root = URL(fileURLWithPath: "/Users/test/Desktop")
    var scope: AutopilotScope {
        AutopilotScope(apps: ["com.apple.mail", "com.apple.Preview"], folders: [], maxEffect: .settings, allowedRoots: [root])
    }
    let access = AppAccessPolicy(category: { _ in nil })

    func call(_ effect: ToolEffect, apps: [String] = [], paths: [String] = [], refusal: String? = nil,
              cls: ActionClass? = nil) -> PolicyCall {
        PolicyCall(toolName: "t", input: [:], effect: effect, apps: apps, paths: paths.map { URL(fileURLWithPath: $0) },
                   requiredAccess: effect == .read ? .read : .act, refusal: refusal, actionClass: cls)
    }

    func evaluate(_ call: PolicyCall, _ level: AutonomyLevel, scope: AutopilotScope? = nil) -> PolicyVerdict {
        PolicyGate.evaluate(call, scope: scope ?? self.scope, access: access, autonomy: level)
    }

    // Level 0

    @Test(arguments: [ToolEffect.localReversible, .destructive, .outward, .settings])
    func levelZeroRefusesEveryChangingEffect(effect: ToolEffect) {
        #expect(evaluate(call(effect), .suggest) == .refuse(PolicyGate.suggestRefusal))
    }

    @Test func levelZeroAlsoStopsABlockedCallAsASuggestRefusal() {
        #expect(evaluate(call(.blocked), .suggest) == .refuse(PolicyGate.suggestRefusal))
    }

    @Test func levelZeroLetsReadsRun() {
        #expect(evaluate(call(.read), .suggest) == .allow)
    }

    @Test func levelZeroKeepsAHardRefusalsOwnReason() {
        let verdict = evaluate(call(.localReversible, refusal: "No Send."), .suggest)
        #expect(verdict == .refuse("No Send."))
    }

    @Test func levelZeroStillRefusesAReadOfADeniedApp() {
        guard case .refuse(let why) = evaluate(call(.read, apps: ["com.apple.Passwords"]), .suggest) else {
            Issue.record("a denied app is refused even for reads"); return
        }
        #expect(why != PolicyGate.suggestRefusal)
    }

    @Test func theSuggestRefusalNamesTheWayOut() {
        #expect(PolicyGate.suggestRefusal.contains("level 0"))
        #expect(PolicyGate.suggestRefusal.contains("Settings > Background tasks > Autonomy"))
    }

    // Level 1

    @Test func levelOneConfirmsAReversibleChange() {
        guard case .confirm = evaluate(call(.localReversible, apps: ["com.apple.mail"]), .confirmEach) else {
            Issue.record("level 1 asks before a reversible change"); return
        }
    }

    @Test func levelOneLetsReadsRun() {
        #expect(evaluate(call(.read), .confirmEach) == .allow)
    }

    @Test(arguments: [ToolEffect.destructive, .outward, .settings])
    func levelOneKeepsTheConfirmationsOfTheV2Table(effect: ToolEffect) {
        guard case .confirm = evaluate(call(effect), .confirmEach) else { Issue.record("\(effect) must ask"); return }
    }

    // Level 2 is the v2 table

    @Test(arguments: [ToolEffect.read, .localReversible, .destructive, .outward, .settings, .blocked])
    func levelTwoIsTheV2Table(effect: ToolEffect) {
        let c = call(effect)
        #expect(evaluate(c, .confirmOutward) == PolicyGate.evaluate(c, scope: scope, access: access))
    }

    @Test func levelTwoRunsAReversibleChangeWithoutAsking() {
        #expect(evaluate(call(.localReversible, apps: ["com.apple.mail"]), .confirmOutward) == .allow)
    }

    @Test func levelThreeWithoutAGrantIsTheV2Table() {
        let c = call(.destructive)
        #expect(evaluate(c, .useGrants) == PolicyGate.evaluate(c, scope: scope, access: access))
    }

    // Verdicts that are not confirmations are never turned into allow

    @Test(arguments: AutonomyLevel.allCases)
    func aRefusalIsNeverAllowedAtAnyLevel(level: AutonomyLevel) {
        let d = decide(call(.outward, refusal: "Mail's Send is never pressed.", cls: .sendEmail), level)
        guard case .refuse = d.verdict else { Issue.record("must refuse at \(level)"); return }
        #expect(d.grant == nil)
    }

    @Test(arguments: AutonomyLevel.allCases)
    func aHandoverIsNeverAllowedAtAnyLevel(level: AutonomyLevel) {
        let d = decide(call(.blocked, cls: .purchaseCommit), level)
        #expect(d.verdict != .allow)
        #expect(d.grant == nil)
    }

    @Test(arguments: AutonomyLevel.allCases)
    func anOutOfScopeStepIsNeverAllowedAtAnyLevel(level: AutonomyLevel) {
        var narrow = scope
        narrow.maxEffect = .localReversible
        let d = decide(call(.outward, cls: .sendEmail), level, scope: narrow)
        #expect(d.verdict != .allow)
        #expect(d.grant == nil)
        if level == .confirmOutward || level == .useGrants {
            guard case .outOfScope = d.verdict else { Issue.record("out of scope at \(level)"); return }
        }
    }

    @Test(arguments: AutonomyLevel.allCases)
    func aFirstUseAppQuestionIsNeverAllowedAtAnyLevel(level: AutonomyLevel) {
        var s = scope
        s.apps.insert("com.example.new")
        let d = decide(call(.outward, apps: ["com.example.new"], cls: .sendEmail), level, scope: s,
                       grant: F.grant(.sendEmail, .app("com.example.new")))
        #expect(d.verdict != .allow)
        #expect(d.grant == nil)
    }

    @Test func qalmItselfStaysRefusedAtLevelThreeWithAGrant() throws {
        var s = scope
        s.apps.insert(AutopilotAppAccessDefaults.ownBundleID)
        // A hand-built grant (the store would refuse it) still cannot open the way.
        let g = F.grant(.sendEmail, .app(AutopilotAppAccessDefaults.ownBundleID))
        let d = decide(call(.outward, apps: [AutopilotAppAccessDefaults.ownBundleID], cls: .sendEmail), .useGrants, scope: s, grant: g)
        guard case .refuse = d.verdict else { Issue.record("must refuse"); return }
        #expect(d.grant == nil)
    }

    @Test(arguments: ["com.apple.systempreferences", "com.apple.Passwords", "com.1password.1password"])
    func aDeniedAppStaysRefusedAtLevelThreeWithAGrant(app: String) {
        var s = scope
        s.apps.insert(app)
        let g = F.grant(.settingsApp, .app(app))
        let d = decide(call(.settings, apps: [app], cls: .settingsApp), .useGrants, scope: s, grant: g)
        guard case .refuse = d.verdict else { Issue.record("must refuse \(app)"); return }
        #expect(d.grant == nil)
    }

    // Grants apply only at level 3

    func decide(_ c: PolicyCall, _ level: AutonomyLevel, scope: AutopilotScope? = nil, grant: AutonomyGrant? = nil,
                request: GrantRequest? = nil, ctx: GrantContext? = nil) -> PolicyDecision {
        let grant = grant ?? F.trashGrant()
        let request = request ?? F.trashRequest()
        return PolicyGate.decide(c, scope: scope ?? self.scope, access: access, autonomy: level, request: request,
                                 grants: [grant], context: ctx ?? F.context(level))
    }

    func trashCall(_ effect: ToolEffect = .destructive) -> PolicyCall {
        call(effect, paths: ["/Users/test/Desktop/a.pdf"], cls: .deleteTrash)
    }

    @Test(arguments: [AutonomyLevel.suggest, .confirmEach, .confirmOutward])
    func aMatchingGrantIsNotUsedBelowLevelThree(level: AutonomyLevel) {
        let d = decide(trashCall(), level)
        #expect(d.grant == nil)
        #expect(d.verdict != .allow)
    }

    @Test func aMatchingGrantTurnsAConfirmationIntoAllowAtLevelThree() {
        let d = decide(trashCall(), .useGrants)
        #expect(d.verdict == .allow)
        #expect(d.grant?.id == "g1")
        #expect(d.grantSkipped.isEmpty)
    }

    @Test func theGateNeedsBothTheRequestAndTheContext() {
        let c = trashCall()
        let noRequest = PolicyGate.decide(c, scope: scope, access: access, autonomy: .useGrants, grants: [F.trashGrant()], context: F.context())
        let noContext = PolicyGate.decide(c, scope: scope, access: access, autonomy: .useGrants, request: F.trashRequest(), grants: [F.trashGrant()])
        for d in [noRequest, noContext] {
            guard case .confirm = d.verdict else { Issue.record("no grant check without request and context"); return }
            #expect(d.grant == nil)
        }
    }

    @Test func theContextLevelMustBeLevelThreeToo() {
        let d = decide(trashCall(), .useGrants, ctx: F.context(.confirmOutward))
        guard case .confirm = d.verdict else { Issue.record("must ask"); return }
        #expect(d.grant == nil)
    }

    @Test func aReversibleChangeNeedsNoGrantAtLevelThree() {
        let c = call(.localReversible, apps: ["com.apple.mail"], cls: .writeLocal)
        let d = PolicyGate.decide(c, scope: scope, access: access, autonomy: .useGrants,
                                  request: GrantRequest(actionClass: .writeLocal), grants: [], context: F.context())
        #expect(d.verdict == .allow)
        #expect(d.grant == nil)
    }

    @Test func aBlockedEffectIsNeverAutoApprovedEvenWithAGrant() {
        // A blocked call whose class is grantable (a raised AX control) still hands over.
        let c = call(.blocked, paths: ["/Users/test/Desktop/a.pdf"], cls: .deleteTrash)
        let d = decide(c, .useGrants)
        guard case .handover = d.verdict else { Issue.record("must hand over"); return }
        #expect(d.grant == nil)
    }

    @Test(arguments: [ActionClass.purchaseCommit, .secretEntry, .scheduleCreate, .memoryWrite, .destructiveOther, .outwardOther])
    func aNeverGrantableClassAsksAtLevelThreeEvenWithAMatchingGrant(cls: ActionClass) {
        let c = call(.destructive, paths: ["/Users/test/Desktop/a.pdf"], cls: cls)
        var request = F.trashRequest()
        request.actionClass = cls
        let d = decide(c, .useGrants, grant: F.grant(cls, .folder(F.desktop)), request: request)
        guard case .confirm = d.verdict else { Issue.record("\(cls) must ask"); return }
        #expect(d.grant == nil)
    }

    @Test func aSkippedGrantKeepsTheConfirmationAndSaysWhy() {
        let d = decide(trashCall(), .useGrants, ctx: F.context(tainted: ["/users/test/desktop/a.pdf (from mail)"]))
        guard case .confirm = d.verdict else { Issue.record("must ask"); return }
        #expect(d.grant == nil)
        #expect(d.grantSkipped.count == 1)
    }

    @Test func aSettingsChangeUnderASettingsGrantRunsAtLevelThree() {
        let g = F.grant(.settingsApp, .app("com.apple.mail"))
        let c = call(.settings, apps: ["com.apple.mail"], cls: .settingsApp)
        let d = PolicyGate.decide(c, scope: scope, access: access, autonomy: .useGrants,
                                  request: GrantRequest(actionClass: .settingsApp, apps: ["com.apple.mail"]),
                                  grants: [g], context: F.context())
        #expect(d.verdict == .allow)
        #expect(d.grant == g)
    }
}

// MARK: - Vetoes (PRD 8.2 "When a grant does not apply")

@Suite struct GrantVetoTests {
    var contactsGrant: AutonomyGrant {
        F.grant(.sendEmail, .app("com.apple.mail"), .init(recipientRule: "contacts"))
    }

    func contactsContext(tainted: [String] = [], injection: Bool = false, entry: AutopilotSubmission.Entry = .commandBar,
                         ruleOfTwo: Bool = false) -> GrantContext {
        F.context(tainted: tainted, injection: injection, entry: entry, ruleOfTwo: ruleOfTwo, contacts: ["bob@evil.test", "sam@example.com"])
    }

    @Test func aTaintedRecipientSkipsTheGrant() {
        // A grant for any recipient: the tainted address (not a contact) is what skips it.
        let anyone = F.grant(.sendEmail, .app("com.apple.mail"))
        let d = F.decide(F.mailRequest(["bob@evil.test"]), [anyone], F.context(tainted: ["bob@evil.test (from mail_find)"]))
        let why = F.skippedReasons(d)
        #expect(why?.count == 1)
        #expect(why?.first?.contains("bob@evil.test") == true)
    }

    /// Phase 2b: the contacts are a trusted store (PRD 8.2 item 1), so a contact's address that
    /// also appeared in an email is not tainted.
    @Test func aContactReadInAnEmailIsNotTainted() {
        let d = F.decide(F.mailRequest(["bob@evil.test"]), [contactsGrant], contactsContext(tainted: ["bob@evil.test (from mail_find)"]))
        #expect(d.grant != nil)
    }

    @Test func anUntaintedRecipientUsesTheGrant() {
        let d = F.decide(F.mailRequest(["sam@example.com"]), [contactsGrant], contactsContext())
        #expect(d.grant == contactsGrant)
    }

    @Test func aTaintedURLSkipsAShareGrant() {
        let g = F.grant(.shareFile, .site("example.com"))
        let request = GrantRequest(actionClass: .shareFile, sites: ["example.com"])
        let d = F.decide(request, [g], F.context(tainted: ["https://example.com/upload (from safari: Page)"]))
        #expect(F.skippedReasons(d)?.first?.contains("came from content") == true)
    }

    @Test func aTaintedPathSkipsATrashGrant() {
        let d = F.decide(F.trashRequest(), [F.trashGrant()], F.context(tainted: ["/users/test/desktop/a.pdf (from mail: x)"]))
        #expect(F.skippedReasons(d)?.count == 1)
    }

    @Test func anAddressTheGrantItselfListsIsNotTainted() {
        let g = F.grant(.sendEmail, .app("com.apple.mail"), .init(recipientRule: "addresses", recipients: ["Bob@Evil.test"]))
        let d = F.decide(F.mailRequest(["bob@evil.test"]), [g], F.context(tainted: ["bob@evil.test (from mail_find)"]))
        #expect(d.grant == g)
    }

    @Test func aDomainTheGrantListsIsNotTainted() {
        let g = F.grant(.sendEmail, .app("com.apple.mail"), .init(recipientRule: "domains", recipientDomains: ["evil.test"]))
        let d = F.decide(F.mailRequest(["bob@evil.test"]), [g], F.context(tainted: ["bob@evil.test (from mail_find)"]))
        #expect(d.grant == g)
    }

    @Test func aTaintedAddressAtAnotherDomainStaysTainted() {
        let g = F.grant(.sendEmail, .app("com.apple.mail"), .init(recipientRule: "domains", recipientDomains: ["example.com"]))
        let d = F.decide(F.mailRequest(["bob@example.com"]), [g], F.context(tainted: ["eve@other.test (from mail_find)"]))
        #expect(F.skippedReasons(d)?.first?.contains("eve@other.test") == true)
    }

    @Test func aConfirmedInjectionHitSkipsEveryGrant() {
        let d = F.decide(F.trashRequest(), [F.trashGrant()], F.context(injection: true))
        #expect(F.skippedReasons(d)?.first?.contains("instructions aimed at an AI") == true)
    }

    @Test(arguments: [AutopilotSubmission.Entry.chat, .drop])
    func aChatHandOffOrADropSkipsEveryGrant(entry: AutopilotSubmission.Entry) {
        let d = F.decide(F.trashRequest(), [F.trashGrant()], F.context(entry: entry))
        #expect(F.skippedReasons(d)?.count == 1)
        #expect(d.grant == nil)
    }

    @Test(arguments: [AutopilotSubmission.Entry.commandBar, .hotkey, .voice, .intent, .job, .followUp])
    func theUsersOwnEntriesKeepTheirGrants(entry: AutopilotSubmission.Entry) {
        #expect(F.decide(F.trashRequest(), [F.trashGrant()], F.context(entry: entry)).grant != nil)
    }

    @Test func theRuleOfTwoVetoesOnlyWhenTheTaskHoldsAllThree() {
        let off = F.decide(F.mailRequest(["sam@example.com"]), [contactsGrant], contactsContext(ruleOfTwo: false))
        #expect(off.grant != nil)
        let on = F.decide(F.mailRequest(["sam@example.com"]), [contactsGrant], contactsContext(ruleOfTwo: true))
        #expect(F.skippedReasons(on)?.first?.contains("every outward action asks") == true)
    }

    @Test func theRuleOfTwoHonoursTheReplyToSenderException() {
        let g = F.grant(.sendEmail, .app("com.apple.mail"), .init(recipientRule: "replyToSender"))
        let reply = F.decide(F.mailRequest(["sam@example.com"], reply: true), [g], F.context(ruleOfTwo: true))
        #expect(reply.grant == g)
    }

    @Test func theReplyExceptionDoesNotCoverOtherRules() {
        let reply = F.decide(F.mailRequest(["sam@example.com"], reply: true), [contactsGrant], contactsContext(ruleOfTwo: true))
        #expect(F.skippedReasons(reply)?.count == 1)
    }

    @Test func theRuleOfTwoVetoCalledDirectly() {
        let veto = RuleOfTwoVeto()
        let r = F.mailRequest(["a@b.co"])
        #expect(veto.veto(r, grant: contactsGrant, context: F.context(ruleOfTwo: false)) == nil)
        #expect(veto.veto(r, grant: contactsGrant, context: F.context(ruleOfTwo: true)) != nil)
    }

    struct DenyEverything: GrantVeto {
        var name: String { "deny" }
        func veto(_ request: GrantRequest, grant: AutonomyGrant, context: GrantContext) -> String? { "custom veto says no" }
    }

    @Test func aCustomVetoIsConsulted() {
        let d = F.decide(F.trashRequest(), [F.trashGrant()], vetoes: [DenyEverything()])
        #expect(F.skippedReasons(d) == ["custom veto says no"])
    }

    @Test func aCustomVetoListReplacesTheDefaults() {
        // No default vetoes: even a confirmed injection no longer skips (the list is the caller's).
        let d = F.decide(F.trashRequest(), [F.trashGrant()], F.context(injection: true), vetoes: [])
        #expect(d.grant != nil)
    }

    @Test func theDefaultVetoesAreTheFourPRDConditions() {
        #expect(GrantMatcher.defaultVetoes.map(\.name).sorted() == ["injection", "ruleOfTwo", "tainted", "unseen"])
    }

    @Test func theFirstGrantThatSurvivesIsUsed() {
        let first = F.trashGrant(id: "a", .init(maxPerDay: 1))
        let second = F.trashGrant(id: "b")
        let d = F.decide(F.trashRequest(), [first, second], F.context(uses: ["a": 1]))
        #expect(d.grant?.id == "b")
    }
}

// MARK: - Constraints (GrantMatcher.violation)

@Suite struct GrantConstraintTests {
    func violation(_ request: GrantRequest, _ c: AutonomyGrant.Constraints, _ ctx: GrantContext = F.context()) -> String? {
        GrantMatcher.violation(request, grant: F.trashGrant(.init()).with(c), context: ctx)
    }

    // maxPerDay

    @Test(arguments: [(0, true), (2, true), (3, false), (9, false)])
    func maxPerDayCountsUsesToday(uses: Int, fits: Bool) {
        #expect((violation(F.trashRequest(), .init(maxPerDay: 3), F.context(uses: ["g1": uses])) == nil) == fits)
    }

    @Test func maxPerDayNamesTheLimit() {
        #expect(violation(F.trashRequest(), .init(maxPerDay: 1), F.context(uses: ["g1": 1]))?.contains("1 a day") == true)
    }

    // maxPerRun

    @Test(arguments: [(0, 1, true), (4, 1, true), (5, 1, false), (3, 2, true), (4, 2, false), (0, 6, false)])
    func maxPerRunAddsTheItemsOfThisCall(done: Int, items: Int, fits: Bool) {
        let names = (0..<items).map { "f\($0).pdf" }
        let v = violation(F.trashRequest(names), .init(maxPerRun: 5), F.context(items: ["g1": done]))
        #expect((v == nil) == fits)
    }

    @Test func maxPerRunIsPerGrant() {
        #expect(violation(F.trashRequest(), .init(maxPerRun: 1), F.context(items: ["other": 50])) == nil)
    }

    // fileFilter

    @Test func fileTypesAllowMatchingExtensionsCaseInsensitively() {
        #expect(violation(F.trashRequest(["a.PDF", "b.png"]), .init(fileFilter: "pdf, png")) == nil)
    }

    @Test func fileTypesRefuseAnotherExtension() {
        let v = violation(F.trashRequest(["a.pdf", "b.docx"]), .init(fileFilter: "pdf"))
        #expect(v?.contains("b.docx") == true)
    }

    @Test func fileTypesRefuseAFileWithoutAnExtension() {
        #expect(violation(F.trashRequest(["README"]), .init(fileFilter: "pdf")) != nil)
    }

    @Test(arguments: [".pdf", "*.pdf", "PDF", " pdf ;", "pdf,"])
    func fileFilterSpellingsAreTolerated(filter: String) {
        #expect(AutonomyGrant.Constraints(fileFilter: filter).fileTypes == ["pdf"])
        #expect(violation(F.trashRequest(["a.pdf"]), .init(fileFilter: filter)) == nil)
    }

    @Test func noFileFilterAllowsAnyType() {
        #expect(violation(F.trashRequest(["a.zip"]), .init()) == nil)
    }

    // olderThanDays

    @Test(arguments: [(30.0, true), (14.0, true), (13.9, false), (0.0, false)])
    func olderThanDaysComparesTheAge(age: Double, fits: Bool) {
        #expect((violation(F.trashRequest(ages: [age]), .init(olderThanDays: 14)) == nil) == fits)
    }

    @Test func anUnknownAgeFails() {
        #expect(violation(F.trashRequest(ages: [nil]), .init(olderThanDays: 14)) != nil)
    }

    @Test func aMissingAgeListFails() {
        let request = GrantRequest(actionClass: .deleteTrash, paths: [F.desktop.appendingPathComponent("a.pdf")], ageDays: [])
        #expect(violation(request, .init(olderThanDays: 1)) != nil)
    }

    @Test func oneYoungFileAmongOldOnesFails() {
        #expect(violation(F.trashRequest(["a.pdf", "b.pdf"], ages: [90, 2]), .init(olderThanDays: 30)) != nil)
    }

    @Test func olderThanZeroAcceptsAnyKnownAge() {
        #expect(violation(F.trashRequest(ages: [0]), .init(olderThanDays: 0)) == nil)
    }

    // attachments

    @Test func noAttachmentsOnTheCallNeedNoList() {
        let g = AutonomyGrant.Constraints(recipientRule: "contacts")
        #expect(violation(F.mailRequest(["a@b.co"]), g, F.context(contacts: ["a@b.co"])) == nil)
    }

    @Test func attachmentsAreRefusedWhenTheGrantListsNone() {
        let v = violation(F.mailRequest(["a@b.co"], attachments: ["/Users/test/Desktop/report.pdf"]), .init())
        #expect(v?.contains("report.pdf") == true)
    }

    @Test func attachmentsAreRefusedWhenTheGrantListsAnEmptyList() {
        #expect(violation(F.mailRequest(["a@b.co"], attachments: ["/x/report.pdf"]), .init(attachments: [])) != nil)
    }

    @Test func aListedAttachmentByFileNameIsAllowed() {
        #expect(violation(F.mailRequest(["a@b.co"], attachments: ["/x/y/Report.PDF"]), .init(attachments: ["report.pdf"])) == nil)
    }

    @Test func oneUnlistedAttachmentAmongListedOnesIsRefused() {
        let v = violation(F.mailRequest(["a@b.co"], attachments: ["/x/report.pdf", "/x/secret.txt"]), .init(attachments: ["report.pdf"]))
        #expect(v?.contains("secret.txt") == true)
    }

    // sourceFolders

    @Test func sourceFoldersAllowFilesInsideThem() {
        let r = GrantRequest(actionClass: .shareFile, sites: ["example.com"], paths: [URL(fileURLWithPath: "/Users/test/Shared/a.pdf")])
        #expect(violation(r, .init(sourceFolders: [URL(fileURLWithPath: "/Users/test/Shared", isDirectory: true)])) == nil)
    }

    @Test func sourceFoldersRefuseFilesOutsideThem() {
        let r = GrantRequest(actionClass: .shareFile, sites: ["example.com"], paths: [URL(fileURLWithPath: "/Users/test/Private/a.pdf")])
        let v = violation(r, .init(sourceFolders: [URL(fileURLWithPath: "/Users/test/Shared", isDirectory: true)]))
        #expect(v?.contains("a.pdf") == true)
    }

    @Test func aSiblingFolderWithTheSamePrefixIsOutsideTheSourceFolder() {
        let r = GrantRequest(actionClass: .shareFile, sites: ["example.com"], paths: [URL(fileURLWithPath: "/Users/test/Shared2/a.pdf")])
        #expect(violation(r, .init(sourceFolders: [URL(fileURLWithPath: "/Users/test/Shared", isDirectory: true)])) != nil)
    }

    // recipient rules

    @Test func theAddressesRuleAllowsListedAddressesCaseInsensitively() {
        let c = AutonomyGrant.Constraints(recipientRule: "addresses", recipients: ["Sam@Example.com", "kim@example.com"])
        #expect(violation(F.mailRequest(["sam@example.com", "KIM@example.com"]), c) == nil)
    }

    @Test func theAddressesRuleRefusesAnUnlistedAddress() {
        let c = AutonomyGrant.Constraints(recipientRule: "addresses", recipients: ["sam@example.com"])
        #expect(violation(F.mailRequest(["sam@example.com", "eve@evil.test"]), c)?.contains("eve@evil.test") == true)
    }

    @Test func theDomainsRuleAllowsAListedDomain() {
        let c = AutonomyGrant.Constraints(recipientRule: "domains", recipientDomains: ["example.com"])
        #expect(violation(F.mailRequest(["a@example.com", "b@Example.com"]), c) == nil)
    }

    @Test(arguments: ["a@evil-example.com", "a@example.com.evil.test", "a@mail.example.com", "example.com", "no-at-sign"])
    func theDomainsRuleRefusesOtherDomainsAndMalformedAddresses(address: String) {
        let c = AutonomyGrant.Constraints(recipientRule: "domains", recipientDomains: ["example.com"])
        #expect(violation(F.mailRequest([address]), c) != nil)
    }

    @Test func theContactsRuleNeedsEveryRecipientToBeAContact() {
        let c = AutonomyGrant.Constraints(recipientRule: "contacts")
        let ctx = F.context(contacts: ["sam@example.com"])
        #expect(violation(F.mailRequest(["sam@example.com"]), c, ctx) == nil)
        #expect(violation(F.mailRequest(["sam@example.com", "eve@evil.test"]), c, ctx)?.contains("eve@evil.test") == true)
    }

    @Test func theReplyToSenderRuleNeedsTheReplyFlag() {
        let c = AutonomyGrant.Constraints(recipientRule: "replyToSender")
        #expect(violation(F.mailRequest(["sam@example.com"], reply: true), c) == nil)
        #expect(violation(F.mailRequest(["sam@example.com"], reply: false), c) != nil)
    }

    @Test(arguments: ["addresses", "domains", "contacts"])
    func aRuleWithNoRecipientOnTheCallCannotBeChecked(rule: String) {
        let c = AutonomyGrant.Constraints(recipientRule: rule, recipients: ["a@b.co"], recipientDomains: ["b.co"])
        #expect(violation(F.mailRequest([]), c)?.contains("no recipient") == true)
    }

    @Test func aReplyWithNoRecipientListIsStillChecked() {
        let c = AutonomyGrant.Constraints(recipientRule: "replyToSender")
        #expect(violation(F.mailRequest([], reply: true), c) == nil)
    }

    @Test func noRuleMeansAnyRecipient() {
        #expect(violation(F.mailRequest(["anyone@anywhere.test"]), .init()) == nil)
    }

    @Test func anUnknownRuleStringImposesNoRecipientCheck() {
        // Validation refuses such a grant (GrantStoreValidationTests); the matcher itself ignores it.
        #expect(AutonomyGrant.Constraints(recipientRule: "everyone").rule == nil)
    }
}

private extension AutonomyGrant {
    func with(_ c: AutonomyGrant.Constraints) -> AutonomyGrant {
        var copy = self
        copy.constraints = c
        return copy
    }
}

// MARK: - Targets (GrantMatcher.covers)

@Suite struct GrantTargetTests {
    func covers(_ target: AutonomyGrant.Target, _ request: GrantRequest) -> Bool { GrantMatcher.covers(target, request) }

    @Test func anAppTargetNeedsTheAppAmongTheCallsApps() {
        #expect(covers(.app("com.apple.mail"), GrantRequest(actionClass: .sendEmail, apps: ["com.apple.mail"])))
        #expect(covers(.app("com.apple.mail"), GrantRequest(actionClass: .sendEmail, apps: ["com.apple.Notes", "com.apple.mail"])))
        #expect(!covers(.app("com.apple.mail"), GrantRequest(actionClass: .sendEmail, apps: ["com.apple.Notes"])))
        #expect(!covers(.app("com.apple.mail"), GrantRequest(actionClass: .sendEmail)))
    }

    @Test(arguments: ["example.com", "www.example.com", "a.b.example.com", "EXAMPLE.com"])
    func aSiteTargetCoversTheDomainAndItsSubdomains(host: String) {
        #expect(covers(.site("example.com"), GrantRequest(actionClass: .submitForm, sites: [host])))
    }

    @Test(arguments: ["evil-example.com", "notexample.com", "example.com.evil.test", "example.org", "com"])
    func aSiteTargetDoesNotCoverLookalikes(host: String) {
        #expect(!covers(.site("example.com"), GrantRequest(actionClass: .submitForm, sites: [host])))
    }

    @Test func aSiteTargetIsMatchedCaseInsensitively() {
        #expect(covers(.site("Example.COM"), GrantRequest(actionClass: .submitForm, sites: ["www.example.com"])))
    }

    @Test func aSiteTargetNeedsEverySiteOfTheCallCovered() {
        #expect(!covers(.site("example.com"), GrantRequest(actionClass: .submitForm, sites: ["example.com", "evil.test"])))
        #expect(!covers(.site("example.com"), GrantRequest(actionClass: .submitForm, sites: [])))
    }

    @Test(arguments: ["/Users/test/Desktop/a.pdf", "/Users/test/Desktop/sub/deeper/a.pdf", "/Users/test/Desktop"])
    func aFolderTargetCoversPathsInsideIt(path: String) {
        #expect(covers(.folder(F.desktop), GrantRequest(actionClass: .deleteTrash, paths: [URL(fileURLWithPath: path)])))
    }

    @Test(arguments: ["/Users/test/Documents/a.pdf", "/Users/test/Desktop2/a.pdf", "/Users/test/Desktop.bak/a.pdf", "/Users/test/Desk", "/Users/test"])
    func aFolderTargetDoesNotCoverOutsidePaths(path: String) {
        #expect(!covers(.folder(F.desktop), GrantRequest(actionClass: .deleteTrash, paths: [URL(fileURLWithPath: path)])))
    }

    @Test func aFolderTargetDoesNotCoverASiblingWithTheSamePrefix() {
        let desk = URL(fileURLWithPath: "/a/Desk", isDirectory: true)
        #expect(!covers(.folder(desk), GrantRequest(actionClass: .deleteTrash, paths: [URL(fileURLWithPath: "/a/Desktop/x.pdf")])))
        #expect(covers(.folder(desk), GrantRequest(actionClass: .deleteTrash, paths: [URL(fileURLWithPath: "/a/Desk/x.pdf")])))
    }

    @Test func aFolderTargetNeedsEveryPathInsideAndAtLeastOne() {
        let ok = F.desktop.appendingPathComponent("a.pdf")
        let out = URL(fileURLWithPath: "/Users/test/Documents/b.pdf")
        #expect(!covers(.folder(F.desktop), GrantRequest(actionClass: .deleteTrash, paths: [ok, out])))
        #expect(!covers(.folder(F.desktop), GrantRequest(actionClass: .deleteTrash, paths: [])))
    }

    @Test func aFolderTargetIsNotFooledByDotDot() {
        let sneaky = URL(fileURLWithPath: "/Users/test/Desktop/../Documents/a.pdf")
        #expect(!covers(.folder(F.desktop), GrantRequest(actionClass: .deleteTrash, paths: [sneaky])))
    }

    @Test func aShortcutTargetMatchesTheNameIgnoringCaseAndAccents() {
        func r(_ name: String?) -> GrantRequest { GrantRequest(actionClass: .runShortcut, shortcut: name) }
        #expect(covers(.shortcut("Log Water"), r("Log Water")))
        #expect(covers(.shortcut("Log Water"), r("log water")))
        #expect(covers(.shortcut("Café"), r("cafe")))
        #expect(!covers(.shortcut("Log Water"), r("Log Water 2")))
        #expect(!covers(.shortcut("Log Water"), r(nil)))
    }

    @Test func anMCPTargetNeedsBothServerAndTool() {
        func r(_ s: String, _ t: String) -> GrantRequest {
            var request = GrantRequest(actionClass: .mcpCall)
            request.mcpTool = (s, t)
            return request
        }
        #expect(covers(.mcpTool(server: "notes", tool: "add"), r("notes", "add")))
        #expect(!covers(.mcpTool(server: "notes", tool: "add"), r("notes", "delete")))
        #expect(!covers(.mcpTool(server: "notes", tool: "add"), r("other", "add")))
        #expect(!covers(.mcpTool(server: "notes", tool: "add"), GrantRequest(actionClass: .mcpCall)))
    }

    @Test func aTargetThatDoesNotCoverMeansNoDecision() {
        let d = F.decide(GrantRequest(actionClass: .deleteTrash, paths: [URL(fileURLWithPath: "/Users/test/Documents/a.pdf")]), [F.trashGrant()])
        #expect(d == .none)
    }
}

// MARK: - Matcher basics and expiry

@Suite struct GrantMatcherTests {
    @Test(arguments: [AutonomyLevel.suggest, .confirmEach, .confirmOutward])
    func nothingMatchesBelowLevelThree(level: AutonomyLevel) {
        #expect(F.decide(F.trashRequest(), [F.trashGrant()], F.context(level)) == .none)
    }

    @Test func aMatchingGrantIsUsedAtLevelThree() {
        #expect(F.decide(F.trashRequest(), [F.trashGrant()]).grant?.id == "g1")
    }

    @Test(arguments: [ActionClass.purchaseCommit, .secretEntry, .scheduleCreate, .memoryWrite, .readLocal, .writeLocal, "bogus.class"])
    func aClassThatIsNotGrantableMatchesNothing(cls: ActionClass) {
        let request = GrantRequest(actionClass: cls, paths: [F.desktop.appendingPathComponent("a.pdf")])
        #expect(F.decide(request, [F.grant(cls, .folder(F.desktop))]) == .none)
    }

    @Test func aGrantForAnotherClassIsIgnored() {
        #expect(F.decide(F.trashRequest(), [F.grant(.writeOverwrite, .folder(F.desktop))]) == .none)
    }

    @Test func anExpiredGrantIsSkippedWithAReason() {
        let g = F.trashGrant(.init(expiresAt: F.now.addingTimeInterval(-1)))
        let why = F.skippedReasons(F.decide(F.trashRequest(), [g]))
        #expect(why?.count == 1)
        #expect(why?.first?.contains("expired") == true)
    }

    @Test func aGrantExpiringExactlyNowIsExpired() {
        let g = F.trashGrant(.init(expiresAt: F.now))
        #expect(F.skippedReasons(F.decide(F.trashRequest(), [g])) != nil)
    }

    @Test func aGrantNotYetExpiredIsUsed() {
        let g = F.trashGrant(.init(expiresAt: F.now.addingTimeInterval(60)))
        #expect(F.decide(F.trashRequest(), [g]).grant == g)
    }

    @Test func anExpiredGrantDoesNotBlockALaterValidOne() {
        let old = F.trashGrant(id: "old", .init(expiresAt: F.now.addingTimeInterval(-10)))
        let fresh = F.trashGrant(id: "fresh")
        #expect(F.decide(F.trashRequest(), [old, fresh]).grant?.id == "fresh")
    }

    @Test func aViolatedConstraintSkipsTheGrantWithItsReason() {
        let g = F.trashGrant(.init(fileFilter: "png"))
        #expect(F.skippedReasons(F.decide(F.trashRequest(["a.pdf"]), [g]))?.first?.contains("a.pdf") == true)
    }

    @Test func everySkippedGrantContributesAReason() {
        let a = F.trashGrant(id: "a", .init(fileFilter: "png"))
        let b = F.trashGrant(id: "b", .init(olderThanDays: 90))
        #expect(F.skippedReasons(F.decide(F.trashRequest(), [a, b]))?.count == 2)
    }

    @Test func noGrantsMeansNone() {
        #expect(F.decide(F.trashRequest(), []) == .none)
    }
}

// MARK: - ActionClass facts (PRD 8.2 table)

@Suite struct ActionClassFactsTests {
    @Test(arguments: [ActionClass.purchaseCommit, .secretEntry, .scheduleCreate, .memoryWrite, .destructiveOther, .outwardOther, "mystery.class"])
    func neverGrantableClasses(cls: ActionClass) {
        #expect(cls.grantability == .never)
        #expect(!cls.isGrantable)
    }

    @Test(arguments: [ActionClass.readLocal, .readWeb, .writeLocal])
    func classesThatNeedNoGrant(cls: ActionClass) {
        #expect(cls.grantability == .notNeeded)
        #expect(!cls.isGrantable)
    }

    @Test(arguments: [ActionClass.writeOverwrite, .deleteTrash, .sendEmail, .sendMessage, .calendarInvite, .submitForm, .shareFile,
                      .postPublic, .settingsApp, .runShortcut, .clipboardWrite, .networkFetch, .mcpCall])
    func grantableClassesHaveATargetKind(cls: ActionClass) {
        #expect(cls.isGrantable)
        #expect(!cls.grantTargetKinds.isEmpty)
    }

    @Test func everyKnownClassHasATitleAndAVerb() {
        for cls in ActionClass.known {
            #expect(cls.title != cls.rawValue, "\(cls)")
            #expect(!cls.receiptVerb.isEmpty)
        }
        #expect(Set(ActionClass.known).count == ActionClass.known.count)
    }

    @Test func theNeverGrantableTargetKindsAreEmpty() {
        for cls in ActionClass.known where !cls.isGrantable { #expect(cls.grantTargetKinds.isEmpty, "\(cls)") }
    }

    @Test func levelsAreOrderedZeroToThree() {
        #expect(AutonomyLevel.allCases.map(\.rawValue) == [0, 1, 2, 3])
        #expect(AutonomyLevel.allCases.allSatisfy { !$0.title.isEmpty && !$0.explanation.isEmpty })
    }

    @Test func aGrantSummaryReadsInWords() {
        let g = F.grant(.sendEmail, .app("com.apple.mail"), .init(recipientRule: "addresses", recipients: ["sam@example.com"]))
        #expect(g.summary(appName: { _ in "Mail" }) == "Send email to sam@example.com from Mail")
        #expect(F.trashGrant().summary().hasPrefix("Move to the Trash in "))
    }
}

// MARK: - ActionClassifier (PRD 8.2)

@Suite struct ActionClassifierTests {
    @Test(arguments: [(ToolEffect.read, ActionClass.readLocal), (.localReversible, .writeLocal), (.destructive, .destructiveOther),
                      (.outward, .outwardOther), (.settings, .settingsApp), (.blocked, .secretEntry)])
    func theFallbackFollowsTheEffect(effect: ToolEffect, expected: ActionClass) {
        #expect(ActionClassifier.fallback(for: effect) == expected)
    }

    @Test(arguments: [(ToolEffect.read, ActionClass.readLocal), (.localReversible, .writeLocal), (.destructive, .destructiveOther),
                      (.outward, .submitForm), (.settings, .settingsApp), (.blocked, .secretEntry)])
    func anAXActionTakesItsClassFromItsLiveTarget(effect: ToolEffect, expected: ActionClass) {
        #expect(ActionClassifier.axClass(for: effect) == expected)
    }

    @Test(arguments: [ToolEffect.read, .localReversible, .destructive, .outward, .settings])
    func aToolWithoutAClassGetsTheFallback(effect: ToolEffect) {
        #expect(ActionClassifier.classify(declared: nil, effect: effect, input: [:]) == ActionClassifier.fallback(for: effect))
    }

    @Test func aGrantableDeclaredClassIsKept() {
        #expect(ActionClassifier.classify(declared: .deleteTrash, effect: .destructive, input: [:]) == .deleteTrash)
        #expect(ActionClassifier.classify(declared: .runShortcut, effect: .outward, input: [:]) == .runShortcut)
    }

    @Test func aNeverGrantableDeclaredClassIsKept() {
        #expect(ActionClassifier.classify(declared: .memoryWrite, effect: .settings, input: [:]) == .memoryWrite)
        #expect(ActionClassifier.classify(declared: .scheduleCreate, effect: .outward, input: [:]) == .scheduleCreate)
    }

    @Test(arguments: [ActionClass.readLocal, .readWeb, .writeLocal])
    func aNotNeededClassRaisedToOutwardBecomesOutwardOther(declared: ActionClass) {
        #expect(ActionClassifier.classify(declared: declared, effect: .outward, input: ["url": "https://a.example/x"]) == .outwardOther)
    }

    @Test(arguments: [ActionClass.readLocal, .readWeb, .writeLocal])
    func aNotNeededClassRaisedToOutwardWithAURLQueryBecomesNetworkFetch(declared: ActionClass) {
        let input: JSON = ["url": "https://a.example/x?token=1"]
        #expect(ActionClassifier.classify(declared: declared, effect: .outward, input: input) == .networkFetch)
    }

    @Test func aNotNeededClassRaisedToSettingsBecomesSettingsApp() {
        #expect(ActionClassifier.classify(declared: .writeLocal, effect: .settings, input: [:]) == .settingsApp)
    }

    @Test func aNotNeededClassStaysWhileTheEffectStaysLow() {
        #expect(ActionClassifier.classify(declared: .readWeb, effect: .read, input: [:]) == .readWeb)
        #expect(ActionClassifier.classify(declared: .writeLocal, effect: .localReversible, input: [:]) == .writeLocal)
    }

    @Test func anOutwardCallWithoutAClassAndWithADataURLIsNetworkFetch() {
        #expect(ActionClassifier.classify(declared: nil, effect: .outward, input: ["url": "https://a.example/?q=1"]) == .networkFetch)
        #expect(ActionClassifier.classify(declared: nil, effect: .outward, input: ["url": "https://a.example/#frag"]) == .networkFetch)
        #expect(ActionClassifier.classify(declared: nil, effect: .outward, input: ["url": "https://a.example/plain"]) == .outwardOther)
    }

    @Test func aFileURLIsNotData() {
        #expect(!ActionClassifier.hasURLWithData(["u": "file:///tmp/a?x=1"]))
        #expect(ActionClassifier.hasURLWithData(["nested": ["list": ["https://a.example/?x=1"]]]))
        #expect(!ActionClassifier.hasURLWithData(["u": "not a url", "n": 3]))
    }

    @Test(arguments: ["Buy this item", "Place your order", "Check out now", "Pay $5", "Subscribe to Pro", "Donate", "Jetzt kaufen", "Acheter"])
    func aBlockedControlWithPurchaseWordsIsPurchaseCommit(reason: String) {
        #expect(ActionClassifier.classify(declared: nil, effect: .blocked, input: [:], blockedReason: reason) == .purchaseCommit)
    }

    @Test(arguments: ["Sign in", "Enter your password", "Accept the terms", "a credential field", "2FA code"])
    func aBlockedControlWithoutPurchaseWordsIsSecretEntry(reason: String) {
        #expect(ActionClassifier.classify(declared: nil, effect: .blocked, input: [:], blockedReason: reason) == .secretEntry)
    }

    @Test func aBlockedCallWithoutAReasonIsSecretEntry() {
        #expect(ActionClassifier.classify(declared: nil, effect: .blocked, input: [:]) == .secretEntry)
    }

    @Test func aBlockedCallKeepsADeclaredPurchaseOrSecretClass() {
        #expect(ActionClassifier.classify(declared: .purchaseCommit, effect: .blocked, input: [:], blockedReason: "sign in") == .purchaseCommit)
        #expect(ActionClassifier.classify(declared: .secretEntry, effect: .blocked, input: [:], blockedReason: "Buy") == .secretEntry)
    }

    @Test func aBlockedCallWithAnotherDeclaredClassIsReclassifiedByTheReason() {
        #expect(ActionClassifier.classify(declared: .deleteTrash, effect: .blocked, input: [:], blockedReason: "Place order") == .purchaseCommit)
        #expect(ActionClassifier.classify(declared: .sendEmail, effect: .blocked, input: [:]) == .secretEntry)
    }

    @Test func aBlockedControlIsNeverAGrantableClass() {
        for reason in [nil, "Buy", "password", "Delete everything"] as [String?] {
            for declared in [nil, .deleteTrash, .sendEmail, .writeLocal] as [ActionClass?] {
                let cls = ActionClassifier.classify(declared: declared, effect: .blocked, input: [:], blockedReason: reason)
                #expect(cls == .purchaseCommit || cls == .secretEntry)
                #expect(!cls.isGrantable)
            }
        }
    }

    /// "book" matches inside "notebook" and "order" inside "border": a credential field described
    /// that way is labelled a purchase. Both classes are never grantable, so it is a
    /// labelling slip only.
    @Test func aSubstringOfAPurchaseWordDoesNotMakeAPurchase() {
        #expect(ActionClassifier.classify(declared: nil, effect: .blocked, input: [:], blockedReason: "Password field in the notebook sign-in") == .secretEntry)
        #expect(ActionClassifier.classify(declared: nil, effect: .blocked, input: [:], blockedReason: "the control says \u{201C}place order\u{201D}") == .purchaseCommit)
    }
}

// MARK: - RateLimiter (PRD 8.2)

@Suite struct RateLimiterTests {
    let limits = RateLimits()
    let now = F.now

    func check(_ limiter: RateLimiter = RateLimiter(), outward: Bool = true, fileOps: Int = 0, taskOutward: Int = 0,
               taskFileOps: Int = 0, approved: Int = 0, limits: RateLimits? = nil) -> RateDecision {
        limiter.check(outward: outward, fileOps: fileOps, taskOutward: taskOutward, taskFileOps: taskFileOps,
                      fileOpsApproved: approved, limits: limits ?? self.limits, now: now)
    }

    func spread(_ count: Int, every seconds: TimeInterval) -> RateLimiter {
        RateLimiter(outwardTimes: (0..<count).map { now.addingTimeInterval(-seconds * Double($0 + 1)) })
    }

    @Test func theDefaultsArePRDValues() {
        #expect(limits == RateLimits(outwardPerTask: 20, outwardPerDay: 100, outwardPerMinute: 5, fileOpsPerTask: 500))
    }

    @Test func theTwentiethOutwardActionOfATaskIsOk() {
        #expect(check(taskOutward: 19) == .ok)
    }

    @Test func theTwentyFirstOutwardActionOfATaskIsOverTheLimit() {
        guard case .overLimit(let why) = check(taskOutward: 20) else { Issue.record("must be over"); return }
        #expect(why.contains("21"))
        #expect(why.contains("20 per task"))
    }

    @Test func theHundredthOutwardActionOfADayIsOk() {
        #expect(check(spread(99, every: 600)) == .ok)
    }

    @Test func theHundredAndFirstOutwardActionOfADayIsOverTheLimit() {
        guard case .overLimit(let why) = check(spread(100, every: 600)) else { Issue.record("must be over"); return }
        #expect(why.contains("101"))
        #expect(why.contains("100 a day"))
    }

    @Test func actionsOlderThanADayDoNotCount() {
        let old = RateLimiter(outwardTimes: (0..<100).map { now.addingTimeInterval(-86_401 - Double($0)) })
        #expect(check(old) == .ok)
    }

    @Test func theFifthActionInAMinuteIsOk() {
        #expect(check(spread(4, every: 10)) == .ok)
    }

    @Test func theSixthActionInAMinuteWaitsForTheOldestToAgeOut() {
        // Five actions 10, 20, 30, 40, 50 s ago: the oldest leaves the window in 10 s.
        guard case .wait(let seconds) = check(spread(5, every: 10)) else { Issue.record("must wait"); return }
        #expect(abs(seconds - 10) < 0.001)
    }

    @Test func theWaitNeverFallsBelowAShortFloor() {
        let limiter = RateLimiter(outwardTimes: (0..<5).map { now.addingTimeInterval(-59.99 + Double($0) * 0.001) })
        guard case .wait(let seconds) = check(limiter) else { Issue.record("must wait"); return }
        #expect(seconds >= 0.1)
    }

    @Test func afterTheWindowTheActionIsOk() {
        #expect(check(spread(5, every: 13)) == .ok) // 13 ... 65 s ago: only four within the last minute
    }

    @Test func aLimitedMinuteDoesNotHoldBackANonOutwardCall() {
        #expect(check(spread(10, every: 1), outward: false) == .ok)
    }

    @Test func nonOutwardCallsIgnoreTheOutwardLimits() {
        #expect(check(outward: false, taskOutward: 500) == .ok)
    }

    @Test func recordingAnOutwardActionCountsIt() {
        var limiter = RateLimiter()
        for i in 0..<5 { limiter.recordOutward(at: now.addingTimeInterval(-Double(i) * 5)) }
        #expect(limiter.outwardTimes.count == 5)
        guard case .wait = check(limiter) else { Issue.record("five in a minute must wait"); return }
    }

    @Test func recordingDropsActionsOlderThanADay() {
        var limiter = RateLimiter(outwardTimes: [now.addingTimeInterval(-90_000), now.addingTimeInterval(-3600)])
        limiter.recordOutward(at: now)
        #expect(limiter.outwardTimes.count == 2)
    }

    @Test func theTaskLimitIsCheckedBeforeTheDayLimit() {
        guard case .overLimit(let why) = check(spread(100, every: 600), taskOutward: 20) else { Issue.record("over"); return }
        #expect(why.contains("per task"))
    }

    // File operations

    @Test func fiveHundredFileOperationsAreOk() {
        #expect(check(outward: false, fileOps: 1, taskFileOps: 499) == .ok)
        #expect(check(outward: false, fileOps: 500) == .ok)
    }

    @Test func theFiveHundredAndFirstFileOperationNeedsABulkPreview() {
        guard case .bulkPreview(let why) = check(outward: false, fileOps: 1, taskFileOps: 500) else { Issue.record("bulk"); return }
        #expect(why.contains("501"))
        #expect(why.contains("500"))
    }

    @Test func aSingleBigCallNeedsABulkPreview() {
        guard case .bulkPreview = check(outward: false, fileOps: 501) else { Issue.record("bulk"); return }
    }

    @Test func fileOperationsAreOkAfterTheUserApprovedThemInBulk() {
        #expect(check(outward: false, fileOps: 1, taskFileOps: 500, approved: 501) == .ok)
        guard case .bulkPreview = check(outward: false, fileOps: 1, taskFileOps: 1001, approved: 501) else { Issue.record("again"); return }
    }

    @Test func noFileOperationsNeverTripTheBulkLimit() {
        #expect(check(outward: false, fileOps: 0, taskFileOps: 9999) == .ok)
    }

    @Test func customLimitsApply() {
        let tight = RateLimits(outwardPerTask: 2, outwardPerDay: 3, outwardPerMinute: 1, fileOpsPerTask: 10)
        #expect(check(taskOutward: 2, limits: tight) != .ok)
        #expect(check(taskOutward: 1, limits: tight) == .ok)
        #expect(check(outward: false, fileOps: 11, limits: tight) != .ok)
    }
}

@MainActor @Suite struct RateLimitSettingsTests {
    @Test func defaultsComeFromSettings() {
        #expect(RateLimits(settings: InMemorySettings()) == RateLimits())
    }

    @Test(arguments: [(0, 1), (-5, 1), (1, 1), (50, 50), (200, 200), (100_000, 200)])
    func outwardPerTaskIsClamped(set: Int, expected: Int) {
        let s = InMemorySettings()
        s.set(.autopilotOutwardPerTask, set)
        #expect(RateLimits(settings: s).outwardPerTask == expected)
    }

    @Test(arguments: [(0, 1), (5000, 1000), (250, 250)])
    func outwardPerDayIsClamped(set: Int, expected: Int) {
        let s = InMemorySettings()
        s.set(.autopilotOutwardPerDay, set)
        #expect(RateLimits(settings: s).outwardPerDay == expected)
    }

    @Test(arguments: [(0, 1), (1000, 60), (10, 10)])
    func outwardPerMinuteIsClamped(set: Int, expected: Int) {
        let s = InMemorySettings()
        s.set(.autopilotOutwardPerMinute, set)
        #expect(RateLimits(settings: s).outwardPerMinute == expected)
    }

    @Test(arguments: [(1, 10), (99_999, 5000), (800, 800)])
    func fileOpsPerTaskIsClamped(set: Int, expected: Int) {
        let s = InMemorySettings()
        s.set(.autopilotFileOpsPerTask, set)
        #expect(RateLimits(settings: s).fileOpsPerTask == expected)
    }
}

// MARK: - GrantSuggester (Always allow...)

@Suite struct GrantSuggesterTests {
    func suggest(_ request: GrantRequest) -> AutonomyGrant? { GrantSuggester.narrowest(request, origin: "Confirmation card: x", now: F.now) }

    @Test func twoPDFsInTheDesktopSuggestTheDesktopFolderAndPDFsAndARunCap() throws {
        let g = try #require(suggest(F.trashRequest(["a.pdf", "b.pdf"])))
        #expect(g.actionClass == .deleteTrash)
        #expect(g.target == .folder(F.desktop))
        #expect(g.constraints.fileFilter == "pdf")
        #expect(g.constraints.maxPerRun == 10)
        #expect(g.constraints.recipientRule == nil)
        #expect(g.origin == "Confirmation card: x")
        #expect(g.createdAt == F.now)
    }

    @Test func differentTypesAreListedSortedAndDeduplicated() throws {
        let g = try #require(suggest(F.trashRequest(["b.png", "a.PDF", "c.pdf"])))
        #expect(g.constraints.fileFilter == "pdf, png")
    }

    @Test func manyTypesSuggestNoFilter() throws {
        let g = try #require(suggest(F.trashRequest(["a.pdf", "b.png", "c.txt", "d.zip"])))
        #expect(g.constraints.fileFilter == nil)
    }

    @Test func aBulkRequestRaisesTheRunCapToItsOwnSize() throws {
        let names = (0..<14).map { "f\($0).pdf" }
        let g = try #require(suggest(F.trashRequest(names)))
        #expect(g.constraints.maxPerRun == 14)
    }

    @Test func filesWithoutExtensionSuggestNoFilter() throws {
        let g = try #require(suggest(F.trashRequest(["README", "LICENSE"])))
        #expect(g.constraints.fileFilter == nil)
    }

    @Test func filesInSeveralFoldersSuggestTheDeepestCommonFolder() throws {
        let r = GrantRequest(actionClass: .deleteTrash, paths: [URL(fileURLWithPath: "/Users/test/Docs/a/1.pdf"), URL(fileURLWithPath: "/Users/test/Docs/b/2.pdf")], itemCount: 2)
        let g = try #require(suggest(r))
        #expect(g.target == .folder(URL(fileURLWithPath: "/Users/test/Docs", isDirectory: true)))
    }

    @Test func filesWithNoUsefulCommonFolderSuggestNothing() {
        let r = GrantRequest(actionClass: .deleteTrash, paths: [URL(fileURLWithPath: "/x/1.pdf"), URL(fileURLWithPath: "/y/2.pdf")], itemCount: 2)
        #expect(suggest(r) == nil)
    }

    @Test func aShortcutSuggestsTheShortcutTarget() throws {
        let g = try #require(suggest(GrantRequest(actionClass: .runShortcut, shortcut: "Log Water")))
        #expect(g.target == .shortcut("Log Water"))
        #expect(g.constraints == AutonomyGrant.Constraints())
    }

    @Test func aShortcutRunWithoutANameSuggestsNothing() {
        #expect(suggest(GrantRequest(actionClass: .runShortcut)) == nil)
    }

    @Test func recipientsAreListedByAddressWithADailyCap() throws {
        let g = try #require(suggest(F.mailRequest(["Sam@Example.com", "kim@example.com", "sam@example.com"])))
        #expect(g.target == .app("com.apple.mail"))
        #expect(g.constraints.recipientRule == "addresses")
        #expect(g.constraints.recipients == ["sam@example.com", "kim@example.com"])
        #expect(g.constraints.maxPerDay == 10)
    }

    @Test func aReplySuggestsTheReplyToSenderRuleWithoutAddresses() throws {
        let g = try #require(suggest(F.mailRequest(["sam@example.com"], reply: true)))
        #expect(g.constraints.recipientRule == "replyToSender")
        #expect(g.constraints.recipients == nil)
    }

    @Test func attachmentsAreListedByFileName() throws {
        let g = try #require(suggest(F.mailRequest(["a@b.co"], attachments: ["/Users/test/Desktop/report.pdf", "/tmp/x/notes.txt"])))
        #expect(g.constraints.attachments == ["report.pdf", "notes.txt"])
    }

    @Test func aSuggestionForAMailWithAttachmentsCoversThatMailAgain() throws {
        let request = F.mailRequest(["a@b.co"], attachments: ["/Users/test/Desktop/report.pdf"])
        let g = try #require(suggest(request))
        #expect(GrantMatcher.violation(request, grant: g, context: F.context()) == nil)
        #expect(F.decide(request, [g]).grant == g)
    }

    @Test func aSuggestionForTheTrashCoversTheCallItCameFrom() throws {
        let request = F.trashRequest(["a.pdf", "b.pdf"])
        let g = try #require(suggest(request))
        #expect(F.decide(request, [g]).grant == g)
    }

    @Test func aSiteClassSuggestsTheSite() throws {
        let g = try #require(suggest(GrantRequest(actionClass: .submitForm, apps: ["com.apple.Safari"], sites: ["Forms.Example.com"])))
        #expect(g.target == .site("forms.example.com"))
        #expect(g.constraints.maxPerDay == 10)
    }

    @Test func severalDifferentSitesFallBackToTheApp() throws {
        let g = try #require(suggest(GrantRequest(actionClass: .submitForm, apps: ["com.apple.Safari"], sites: ["a.example", "b.example"])))
        #expect(g.target == .app("com.apple.Safari"))
    }

    @Test func aShareClassCannotFallBackToAnApp() {
        #expect(suggest(GrantRequest(actionClass: .shareFile, apps: ["com.apple.Safari"], sites: ["a.example", "b.example"])) == nil)
    }

    @Test func anMCPCallSuggestsTheTool() throws {
        var r = GrantRequest(actionClass: .mcpCall)
        r.mcpTool = ("notes", "add")
        let g = try #require(suggest(r))
        #expect(g.target == .mcpTool(server: "notes", tool: "add"))
    }

    @Test func aSendWithoutAnAppSuggestsNothing() {
        #expect(suggest(GrantRequest(actionClass: .sendEmail, recipients: ["a@b.co"])) == nil)
    }

    @Test(arguments: [ActionClass.purchaseCommit, .secretEntry, .scheduleCreate, .memoryWrite, .destructiveOther, .outwardOther,
                      .readLocal, .readWeb, .writeLocal, "bogus.class"])
    func aClassThatIsNotGrantableSuggestsNothing(cls: ActionClass) {
        #expect(suggest(GrantRequest(actionClass: cls, apps: ["com.apple.mail"], paths: [F.desktop.appendingPathComponent("a.pdf")],
                                     shortcut: "x")) == nil)
    }

    @Test(arguments: ["com.apple.systempreferences", "com.apple.Passwords", AutopilotAppAccessDefaults.ownBundleID])
    func aDeniedAppIsNeverSuggested(app: String) {
        #expect(suggest(GrantRequest(actionClass: .settingsApp, apps: [app])) == nil)
        #expect(suggest(GrantRequest(actionClass: .sendEmail, apps: [app], recipients: ["a@b.co"])) == nil)
    }

    @Test func everySuggestionPassesValidation() {
        let requests: [GrantRequest] = [
            F.trashRequest(["a.pdf"]), F.trashRequest(["a.pdf", "b.png"]), F.mailRequest(["a@b.co"]),
            F.mailRequest(["a@b.co"], attachments: ["/x/a.pdf"]), F.mailRequest(["a@b.co"], reply: true),
            GrantRequest(actionClass: .runShortcut, shortcut: "S"),
            GrantRequest(actionClass: .submitForm, sites: ["a.example"]), GrantRequest(actionClass: .shareFile, sites: ["a.example"]),
            GrantRequest(actionClass: .settingsApp, apps: ["com.apple.Preview"]),
            GrantRequest(actionClass: .sendMessage, apps: ["com.apple.MobileSMS"], recipients: ["+15551234567"]),
        ]
        for r in requests {
            guard let g = suggest(r) else { Issue.record("no suggestion for \(r.actionClass)"); continue }
            #expect(GrantStore.validate(g) == nil, "\(r.actionClass)")
        }
    }
}
