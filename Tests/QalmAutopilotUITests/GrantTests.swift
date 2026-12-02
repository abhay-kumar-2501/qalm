import Foundation
import QalmCore
import AppKit
import SwiftUI
import Testing
@testable import QalmAutopilotUI

@MainActor @Suite struct GrantSheetModelTests {
    private func suggestion() -> AutonomyGrant {
        AutonomyGrant(actionClass: .sendEmail, target: .app("com.apple.mail"),
                      constraints: .init(recipientRule: AutonomyGrant.RecipientRule.addresses.rawValue, maxPerDay: 3,
                                         recipients: ["sam@example.com"]),
                      origin: "Confirmation card, task 1")
    }

    @Test func aSuggestionIsSavedUnchanged() throws {
        let grant = suggestion()
        #expect(GrantForm(grant: grant).build() == grant)
        let trash = AutonomyGrant(actionClass: .deleteTrash, target: .folder(URL(fileURLWithPath: "/Users/x/Downloads")),
                                  constraints: .init(fileFilter: "pdf, png", expiresAt: Date(timeIntervalSince1970: 2_000_000_000), maxPerRun: 5, olderThanDays: 30),
                                  origin: "Confirmation card")
        #expect(GrantForm(grant: trash).build() == trash)
        let share = AutonomyGrant(actionClass: .shareFile, target: .site("example.com"),
                                  constraints: .init(sourceFolders: [URL(fileURLWithPath: "/Users/x/Documents/Share")]), origin: "x")
        #expect(GrantForm(grant: share).build() == share)
    }

    @Test func aRefusedEditedGrantShowsItsReasonAndIsNotAnswered() throws {
        let request = AutopilotPendingRequest(reason: .confirmation, prompt: "Send?", actionClass: .sendEmail, suggestedGrant: suggestion())
        var answers: [AutopilotAnswer] = []
        // Another class than the card's.
        var form = GrantForm(grant: suggestion())
        form.setClass(.sendMessage)
        form.targetText = "com.apple.MobileSMS"
        let otherClass = try #require(form.build())
        let why1 = PendingRequestView.answerGrant(otherClass, for: request) { answers.append($0) }
        #expect(why1 == "The grant is for \(ActionClass.sendMessage.rawValue), not \(ActionClass.sendEmail.rawValue).")
        // The store would refuse the target (qalm itself).
        var own = GrantForm(grant: suggestion())
        own.targetText = AutopilotAppAccessDefaults.ownBundleID
        let ownGrant = try #require(own.build())
        let why2 = PendingRequestView.answerGrant(ownGrant, for: request) { answers.append($0) }
        #expect(why2 == "A grant can never cover qalm itself.")
        #expect(GrantForm.refusal(of: ownGrant, expected: .sendEmail) == why2)
        #expect(answers.isEmpty)
    }

    @Test func anAcceptableEditedGrantIsAnswered() throws {
        let request = AutopilotPendingRequest(reason: .confirmation, prompt: "Send?", actionClass: .sendEmail, suggestedGrant: suggestion())
        var form = GrantForm(grant: suggestion())
        form.maxPerDay = 10
        let edited = try #require(form.build())
        var answers: [AutopilotAnswer] = []
        #expect(PendingRequestView.answerGrant(edited, for: request) { answers.append($0) } == nil)
        #expect(answers == [.grant(edited)])
    }

    @Test func wideningIsDeliberate() throws {
        var form = GrantForm(grant: suggestion())
        form.maxPerDay = 10
        form.recipientsText = "sam@example.com, kim@example.com"
        let built = try #require(form.build())
        #expect(built.constraints.maxPerDay == 10 && built.constraints.recipients == ["sam@example.com", "kim@example.com"])
    }

    @Test func eachClassAllowsOnlyItsTargetKinds() {
        #expect(GrantForm.targetKinds(for: .sendEmail) == [.app])
        #expect(GrantForm.targetKinds(for: .runShortcut) == [.shortcut])
        #expect(GrantForm.targetKinds(for: .shareFile) == [.site])
        #expect(GrantForm.targetKinds(for: .deleteTrash) == [.app, .folder])
        #expect(GrantForm.targetKinds(for: .mcpCall) == [.mcpTool])
        for cls in GrantForm.grantableClasses {
            #expect(!GrantForm.targetKinds(for: cls).isEmpty, "\(cls)")
            #expect(Set(GrantForm.targetKinds(for: cls)) == cls.grantTargetKinds)
        }
        var form = GrantForm()
        form.setClass(.runShortcut)
        #expect(form.targetKind == .shortcut)
    }

    @Test func onlyGrantableClassesAreOffered() {
        let offered = Set(GrantForm.grantableClasses)
        for never in [ActionClass.purchaseCommit, .secretEntry, .scheduleCreate, .memoryWrite, .readLocal, .writeLocal, .destructiveOther, .outwardOther] {
            #expect(!offered.contains(never), "\(never)")
        }
        #expect(offered.contains(.sendEmail) && offered.contains(.deleteTrash) && offered.contains(.shareFile))
        #expect(offered.allSatisfy { $0.isGrantable })
    }

    @Test func constraintFieldsFollowTheClass() {
        #expect(GrantForm.fields(for: .sendEmail).isSuperset(of: [.recipients, .attachments, .maxPerDay]))
        #expect(GrantForm.fields(for: .calendarInvite).contains(.recipients) && !GrantForm.fields(for: .calendarInvite).contains(.attachments))
        #expect(GrantForm.fields(for: .deleteTrash).isSuperset(of: [.fileTypes, .olderThan, .maxPerRun]))
        #expect(GrantForm.fields(for: .shareFile).contains(.sourceFolders))
        #expect(!GrantForm.fields(for: .runShortcut).contains(.recipients))
    }

    @Test func validationAndLiveSummary() throws {
        var form = GrantForm()
        #expect(form.problem != nil && form.build() == nil)
        form.targetText = "com.apple.mail"
        form.recipientRule = .addresses
        #expect(form.problem?.contains("address") == true)
        form.recipientsText = "sam@example.com"
        #expect(form.problem == nil)
        #expect(form.summary.hasPrefix("Send email to sam@example.com from "))
        form.setClass(.runShortcut)
        form.targetText = "Log Water"
        #expect(form.build()?.target == .shortcut("Log Water"))
        #expect(form.build()?.constraints.recipientRule == nil)
        form.maxPerDay = 0
        #expect(form.problem != nil)
    }

    @Test func expiryIsOptional() throws {
        var form = GrantForm()
        form.targetText = "com.apple.mail"; form.recipientRule = .contacts
        #expect(form.build()?.constraints.expiresAt == nil && form.hints.contains { $0.contains("expire") })
        form.expiryEnabled = true
        #expect(form.build()?.constraints.expiresAt == form.expiry)
    }
}

@MainActor @Suite struct RateLimitAndGrantListTests {
    @Test func raisingAboveTheDefaultIsFlaggedLoweringIsNot() {
        for row in RateLimitRow.all {
            #expect(!row.isRaised(row.builtIn) && row.warning(for: row.builtIn) == nil)
            #expect(!row.isRaised(row.range.lowerBound) && row.warning(for: row.range.lowerBound) == nil)
            #expect(row.isRaised(row.builtIn + 1) && row.warning(for: row.builtIn + 1) != nil)
        }
    }

    @Test func theSettingsModelStoresLevelAndLimits() {
        let h = UIHarness()
        let model = AutopilotSettingsModel(settings: h.settings)
        #expect(model.autonomyLevel == .confirmOutward && !model.anyRateLimitChanged)
        model.autonomyLevel = .useGrants
        model.setRateLimit("perDay", 40)
        #expect(h.settings.get(.autopilotAutonomyLevel) == .useGrants && h.settings.get(.autopilotOutwardPerDay) == 40)
        model.setRateLimit("perDay", 400)
        #expect(model.anyRateLimitChanged)
        model.resetRateLimits()
        #expect(!model.anyRateLimitChanged)
    }

    @Test func listSaveRevokeAndExpireNow() throws {
        let engine = FakeAutopilot()
        let grant = AutonomyGrant(actionClass: .runShortcut, target: .shortcut("Log Water"), origin: "Settings", uses: 2)
        engine.grants = [grant]
        let list = GrantsListModel(control: engine)
        #expect(list.grants == [grant])
        let now = Date()
        #expect(list.expireNow(grant, now: now) == nil)
        #expect(list.grants.first?.constraints.expiresAt == now && list.grants.first?.uses == 2)
        #expect(GrantRowText.make(list.grants[0], now: now.addingTimeInterval(1)).expired)
        list.revoke(grant.id)
        #expect(engine.revoked == [grant.id] && list.grants.isEmpty)
        engine.saveRefusal = "That target is denied."
        #expect(list.save(grant) == "That target is denied.")
    }

    @Test func rowTextNamesUsesAndExpiry() {
        let grant = AutonomyGrant(actionClass: .sendEmail, target: .app("com.apple.mail"),
                                  constraints: .init(recipientRule: "contacts", maxPerDay: 5), origin: "x", uses: 1)
        let text = GrantRowText.make(grant, appName: { _ in "Mail" })
        #expect(text.target == "Mail" && text.uses == "Used once" && text.lastUsed == "Never used" && text.expiry == "No expiry")
        #expect(text.limits.contains("5 a day") && text.limits.contains("no attachments"))
    }
}

@MainActor @Suite struct ConfirmationCardAndPlanTests {
    private func request(grant: AutonomyGrant?) -> AutopilotPendingRequest {
        AutopilotPendingRequest(reason: .confirmation, prompt: "Send?", details: ["To: sam@example.com"],
                                actionClass: .sendEmail, suggestedGrant: grant)
    }

    @Test func alwaysAllowIsHiddenWithoutASuggestion() {
        #expect(PendingRequestView.alwaysAllowGrant(for: request(grant: nil)) == nil)
        let grant = AutonomyGrant(actionClass: .sendEmail, target: .app("com.apple.mail"), origin: "x")
        #expect(PendingRequestView.alwaysAllowGrant(for: request(grant: grant)) == grant)
        let never = AutonomyGrant(actionClass: .purchaseCommit, target: .site("shop.example"), origin: "x")
        #expect(PendingRequestView.alwaysAllowGrant(for: request(grant: never)) == nil)
    }

    @Test func alwaysAllowAnswersWithTheEditedGrant() throws {
        let h = UIHarness()
        let model = TaskPanelModel(control: h.engine, location: TaskLogLocation(baseDirectory: h.directory))
        let suggested = AutonomyGrant(actionClass: .sendEmail, target: .app("com.apple.mail"),
                                      constraints: .init(recipientRule: "addresses", recipients: ["sam@example.com"]), origin: "card")
        var form = GrantForm(grant: suggested)
        form.maxPerDay = 4
        let edited = try #require(form.build())
        let id = TaskID()
        model.answer(.grant(edited), for: id)
        #expect(h.engine.calls == [.answer(.grant(edited), id)])
        #expect(edited.constraints.maxPerDay == 4 && edited.constraints.recipients == ["sam@example.com"])
    }

    @Test func theCardAndSheetRender() {
        let grant = AutonomyGrant(actionClass: .sendEmail, target: .app("com.apple.mail"), origin: "x")
        let req = request(grant: grant)
        let view = PendingRequestView(task: Snap.task(.awaitingUser(.confirmation), pending: req), request: req, onResponse: { _ in }, onAnswer: { _ in })
        #expect(fit(view) > 100)
        let sheet = GrantSheet(grant: grant, onSave: { _ in nil }, onCancel: {})
        #expect(fit(sheet) > 100)
        let blank = GrantSheet(onSave: { _ in nil }, onCancel: {})
        #expect(fit(blank) > 100)
    }

    @Test func thePlanCardPickerCallsSetAutonomy() {
        let h = UIHarness()
        let id = TaskID()
        let model = TaskPanelModel(control: h.engine, location: TaskLogLocation(baseDirectory: h.directory))
        model.setAutonomy(.useGrants, for: id)
        #expect(h.engine.autonomySet.count == 1 && h.engine.autonomySet[0].0 == .useGrants && h.engine.autonomySet[0].1 == id)
        var task = Snap.task(.awaitingStart, plan: Snap.simplePlan)
        task.autonomy = .confirmEach
        var draft = task.instruction
        let card = PlanCardView(task: task, draft: Binding(get: { draft }, set: { draft = $0 }), onStart: {}, onRevise: { _ in }, onDiscard: {},
                                onSetAutonomy: { model.setAutonomy($0, for: id) })
        #expect(fit(card) > 150)
    }
}

@MainActor private func fit<V: View>(_ view: V, width: CGFloat = 520) -> CGFloat {
    let host = NSHostingView(rootView: view.frame(width: width))
    host.frame = NSRect(x: 0, y: 0, width: width, height: 800)
    host.layoutSubtreeIfNeeded()
    return host.fittingSize.height
}
