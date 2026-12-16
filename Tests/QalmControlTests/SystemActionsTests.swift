import QalmCore
import Testing
@testable import QalmControl

/// Ported from QalmLauncherTests (the system commands moved to Control), plus the verb path.
@MainActor struct SystemActionsTests {
    @MainActor struct Rig {
        let actions: SystemActions
        let permissions = MockPermissions()
        let confirm = MockConfirm()
        let keys = MockKeystrokes()
        let scripts = MockScripts()
        let processes = MockProcesses()
        let notifier = MockNotifier()
        let host = MockHost()
        let notices: RecordingNoticePresenter
        init() {
            let notices = RecordingNoticePresenter()
            self.notices = notices
            actions = SystemActions(permissions: permissions, confirm: confirm, keystrokes: keys,
                                    scripts: scripts, processes: processes, notifier: notifier,
                                    inform: { notices.show(Notice(id: SystemActions.infoNoticeID, title: $0, message: $1)) },
                                    settleDelay: .milliseconds(1))
            let host = host
            keys.hostVisibleAtPost = { host.isVisible }
        }
    }

    @Test func systemActionsMatchOnKeywords() {
        #expect(SystemAction.emptyTrash.score(for: "trash") != nil)
        #expect(SystemAction.toggleDarkMode.score(for: "dark") != nil)
        #expect(SystemAction.lock.score(for: "lock") != nil)
        #expect(SystemAction.sleep.score(for: "sle") != nil)
        #expect(SystemAction.sleep.score(for: "trash") == nil)
        #expect(SystemAction.lock.score(for: "") == nil)
        let score = SystemAction.lock.score(for: "lock") ?? 0
        #expect(score >= 0.5 && score <= 0.9)
    }

    @Test func emptyTrashDoesNothingUnlessConfirmed() async {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .ok("12\n")
        rig.confirm.answer = false
        await rig.actions.run(.emptyTrash, host: rig.host)
        #expect(rig.confirm.requests.count == 1)
        #expect(rig.scripts.ran == [SystemActions.trashCountScript])   // never the delete script
        #expect(rig.host.hideCount == 1)
    }

    @Test func confirmedEmptyTrashRunsAndShowsTheCount() async throws {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .ok("12")
        rig.confirm.answer = true
        await rig.actions.run(.emptyTrash, host: rig.host)
        let request = try #require(rig.confirm.requests.first)
        #expect(request.style == .destructive)
        #expect(request.message.contains("12 items"))
        #expect(rig.scripts.ran == [SystemActions.trashCountScript, SystemActions.emptyTrashScript])
    }

    @Test func singularItem() async throws {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .ok("1")
        await rig.actions.run(.emptyTrash, host: rig.host)
        #expect(try #require(rig.confirm.requests.first).message.contains("1 item "))
    }

    @Test func emptyTrashWithNothingInIt() async {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .ok("0")
        rig.confirm.answer = true
        await rig.actions.run(.emptyTrash, host: rig.host)
        #expect(rig.confirm.requests.isEmpty)
        #expect(rig.scripts.ran.count == 1)
        // Information only: a notice, never the modal alert that takes focus from the user's app.
        #expect(rig.notifier.reports.isEmpty)
        #expect(rig.notices.shown.map(\.title) == ["The Trash is empty"])
    }

    @Test func anEmptyTrashFromTheFeatureIsAQuietNotice() async throws {
        let h = ControlHarness()
        h.feature.start()
        h.scripts.outcomes[SystemActions.trashCountScript] = .ok("0")
        await h.feature.system.run(.emptyTrash, host: h.host)
        #expect(h.notifier.reports.isEmpty)
        let notice = try #require(h.notices.shown.last)
        #expect(notice.id == SystemActions.infoNoticeID)
        #expect(notice.title == "The Trash is empty")
        #expect(notice.isInformational)
    }

    @Test func deniedAutomationIsReportedBeforeAnyEvent() async {
        let rig = Rig()
        rig.permissions.statuses[.automationFinder] = .denied
        rig.confirm.answer = true
        await rig.actions.run(.emptyTrash, host: rig.host)
        #expect(rig.scripts.ran.isEmpty)
        #expect(rig.confirm.requests.isEmpty)
        #expect(rig.notifier.reports.first?.permission == .automationFinder)
    }

    @Test func automationRefusedAtRunTimeIsReported() async {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .notPermitted
        await rig.actions.run(.emptyTrash, host: rig.host)
        #expect(rig.notifier.reports.first?.permission == .automationFinder)
        #expect(rig.confirm.requests.isEmpty)
    }

    @Test func scriptFailureIsReportedAndNothingIsDeleted() async {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .ok("3")
        rig.scripts.outcomes[SystemActions.emptyTrashScript] = .failed("boom")
        rig.confirm.answer = true
        await rig.actions.run(.emptyTrash, host: rig.host)
        #expect(rig.notifier.reports.last?.message == "boom")
    }

    @Test func darkModeUsesSystemEvents() async {
        let rig = Rig()
        await rig.actions.run(.toggleDarkMode, host: rig.host)
        #expect(rig.scripts.ran == [SystemActions.darkModeScript])
        #expect(SystemActions.darkModeScript.contains("appearance preferences"))
        #expect(rig.notifier.reports.isEmpty)

        let denied = Rig()
        denied.permissions.statuses[.automationSystemEvents] = .denied
        await denied.actions.run(.toggleDarkMode, host: denied.host)
        #expect(denied.scripts.ran.isEmpty)
        #expect(denied.notifier.reports.first?.permission == .automationSystemEvents)

        let refused = Rig()
        refused.scripts.outcomes[SystemActions.darkModeScript] = .notPermitted
        await refused.actions.run(.toggleDarkMode, host: refused.host)
        #expect(refused.notifier.reports.first?.permission == .automationSystemEvents)
    }

    @Test func sleepLaunchesPmset() async {
        let rig = Rig()
        await rig.actions.run(.sleep, host: rig.host)
        #expect(rig.processes.launched.first?.0 == "/usr/bin/pmset")
        #expect(rig.processes.launched.first?.1 == ["sleepnow"])
    }

    @Test func lockHidesTheBarThenPostsTheKeystroke() async {
        let rig = Rig()
        await rig.actions.run(.lock, host: rig.host)
        #expect(rig.keys.posted == [.lockScreen])
        #expect(rig.keys.visibleWhenPosted == [false])
    }

    @Test func lockWithoutAccessibilityPointsToSettings() async {
        let rig = Rig()
        rig.keys.error = KeystrokeError.accessibilityNotGranted
        await rig.actions.run(.lock, host: rig.host)
        #expect(rig.notifier.reports.first?.permission == .accessibility)
    }

    @Test func providerListsActionsAndRunsThem() async throws {
        let rig = Rig()
        let provider = SystemProvider(actions: rig.actions)
        #expect(provider.id == "control.system")
        #expect(provider.feature == .control)
        let items = try #require(await collect(provider, "trash").first)
        #expect(items.first?.title == "Empty Trash")
        #expect((items.first?.score ?? 0) > 0.5)
        let dark = try #require(await collect(provider, "dark").first?.first)
        #expect(dark.title == "Toggle Dark Mode")
        _ = await dark.action(CommandContext(query: CommandQuery(text: "dark", sequence: 1), host: rig.host, targetApp: nil))
        #expect(rig.scripts.ran == [SystemActions.darkModeScript])
        #expect(await collect(provider, "").isEmpty)
        #expect(await collect(provider, "? lock").isEmpty)
        #expect(await collect(provider, "xqzv").isEmpty)
    }

    @Test func providerIsEmptyWhileSwitchedOff() async {
        let rig = Rig()
        let on = Flag()
        let provider = SystemProvider(actions: rig.actions, isEnabled: { on.value })
        #expect(await collect(provider, "lock").isEmpty)
        on.value = true
        #expect(await rows(provider, "lock").first?.title == "Lock Screen")
    }

    // MARK: Verb path

    @Test func emptyTrashAsVerbNeverAsksAndNeverShowsAnAlert() async {
        let rig = Rig()
        rig.scripts.outcomes[SystemActions.trashCountScript] = .ok("4")
        let outcome = await rig.actions.runAsVerb(.emptyTrash)
        #expect(outcome == .done(nil))
        #expect(rig.confirm.requests.isEmpty)
        #expect(rig.scripts.ran == [SystemActions.trashCountScript, SystemActions.emptyTrashScript])
        #expect(rig.notifier.reports.isEmpty)
        #expect(rig.host.hideCount == 0)
    }

    @Test func verbFailuresComeBackAsOutcomes() async {
        let rig = Rig()
        rig.permissions.statuses[.automationFinder] = .denied
        if case .failed(let message) = await rig.actions.runAsVerb(.emptyTrash) {
            #expect(message.contains("Automation access to Finder"))
        } else {
            Issue.record("expected failure")
        }
        rig.scripts.outcomes[SystemActions.trashCountScript] = .ok("0")
        rig.permissions.statuses[.automationFinder] = .granted
        #expect(await rig.actions.runAsVerb(.emptyTrash) == .done("There is nothing to delete."))
        #expect(rig.notifier.reports.isEmpty)
    }

    @Test func effectClasses() {
        #expect(SystemAction.emptyTrash.effect == .destructive)
        #expect(SystemAction.lock.effect == .benign)
        #expect(SystemAction.sleep.effect == .benign)
        #expect(SystemAction.toggleDarkMode.effect == .benign)
        #expect(SystemAction.allCases.map(\.verbID) == ["control.lock", "control.sleep", "control.toggleDarkMode", "control.emptyTrash"])
    }
}

@MainActor struct OsascriptOutcomeTests {
    @Test func mapsExitStatusAndTheAutomationDeniedCode() {
        #expect(AppleScriptRunner.outcome(status: 0, stdout: "3\n", stderr: "") == .ok("3"))
        #expect(AppleScriptRunner.outcome(status: 1, stdout: "",
                                          stderr: "execution error: Not authorized to send Apple events to Finder. (-1743)")
                == .notPermitted)
        #expect(AppleScriptRunner.outcome(status: 1, stdout: "", stderr: "boom\n") == .failed("boom"))
        #expect(AppleScriptRunner.outcome(status: 2, stdout: "", stderr: "") == .failed("The script failed (code 2)."))
    }

    @Test func aRealScriptRunsWithoutBlockingTheCaller() async {
        // Pure AppleScript, no app is addressed, so no Automation consent is involved.
        let outcome = await AppleScriptRunner().run("return 1 + 1")
        #expect(outcome == .ok("2"))
    }
}
