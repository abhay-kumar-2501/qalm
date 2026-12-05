import Foundation
import QalmCore
import Testing
import UserNotifications
@testable import QalmIsland

/// The feature's switches (6.6 item 13) and the Ambient verbs (10B.3).
@MainActor @Suite struct IslandFeatureTests {
    let h = IslandHarness()

    @Test func islandOffMeansNoWindowsListenersOrPostCost() {
        h.settings.set(.islandVisible, false)
        let feature = h.makeFeature()
        feature.start()
        #expect(feature.diagnostics == .off)
        #expect(h.surfaces.made.isEmpty)
        #expect(h.activities.observerCount == 0)
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(h.system.observerCount == 0)
        #expect(h.power.observerCount == 0)
        // A post with nobody listening schedules nothing.
        h.activities.post(islandActivity("audio.volume", .audio, .transient(seconds: 1.6)))
        #expect(h.scheduler.pending == 0)

        h.settings.set(.islandVisible, true)
        #expect(feature.diagnostics.windowsOnScreen == 1)      // one panel: the notch
        #expect(h.activities.observerCount == 1)
        h.settings.set(.islandVisible, false)
        #expect(feature.diagnostics == .off)
        #expect(h.activities.observerCount == 0)
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(h.surfaces.live.isEmpty)
        feature.stop()
    }

    @Test func stopRemovesEverythingIncludingVerbs() {
        let feature = h.makeFeature()
        feature.start()
        #expect(h.verbs.verb("ambient.alert") != nil)
        #expect(h.verbs.verb("ambient.notify") != nil)
        #expect(h.activities.observerCount == 1)
        feature.stop()
        #expect(feature.diagnostics == .off)
        #expect(h.verbs.verb("ambient.alert") == nil)
        #expect(h.activities.observerCount == 0)
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(h.system.observerCount == 0)
        #expect(h.power.observerCount == 0)
        #expect(h.surfaces.live.isEmpty)
        #expect(h.scheduler.pending == 0)
    }

    @Test func ambientAlertShowsOnTheIsland() async {
        let feature = h.makeFeature()
        feature.start()
        let outcome = await h.verbs.run("ambient.alert", ["text": .text("Backup done"), "title": .text("Backup")],
                                        context: VerbContext(initiator: .automation(ruleID: "r1")))
        #expect(outcome == .done(nil))
        let primary = feature.controller?.content.presentation.primary
        #expect(primary?.id.hasPrefix("ambient.alert.") == true)
        #expect(primary?.activity.subtitle == "Backup done")
        #expect(primary?.activity.lifetime == .transient(seconds: 8))
        #expect(h.surfaces.live[0].last?.mode.isExpanded == false)  // a notice never opens the Island by itself
        #expect(h.verbs.effect(of: "ambient.alert", ["text": .text("x")]) == .benign)
        feature.stop()
    }

    @Test func ambientAlertBecomesANotificationWhileTheIslandIsHidden() async {
        h.settings.set(.islandVisible, false)
        let feature = h.makeFeature()
        feature.start()
        let outcome = await h.verbs.run("ambient.alert", ["text": .text("Hi")], context: VerbContext(initiator: .user))
        if case .done(let message) = outcome { #expect(message != nil) } else { Issue.record("\(outcome)") }
        #expect(h.notifier.sent.map(\.body) == ["Hi"])
        feature.stop()
    }

    /// D19: a fixed ID made every alert replace the one before it.
    @Test func eachAmbientAlertHasItsOwnID() async {
        let feature = h.makeFeature()
        feature.start()
        for text in ["First", "Second"] {
            _ = await h.verbs.run("ambient.alert", ["text": .text(text)], context: VerbContext(initiator: .user))
        }
        let ids = h.activities.current.filter { $0.id.hasPrefix("ambient.alert") }.map(\.id)
        #expect(Set(ids).count == 2)
        #expect(h.activities.current.contains { $0.readout == .text("First") })
        #expect(h.activities.current.contains { $0.readout == .text("Second") })
        feature.stop()
    }

    /// D18: no mid-event permission prompt, and a failure is reported, not swallowed.
    @Test func notificationsThatAreNotAuthorizedFail() async {
        h.notifier.isAuthorized = false
        let feature = h.makeFeature()
        feature.start()
        let notify = await h.verbs.run("ambient.notify", ["text": .text("Done")], context: VerbContext(initiator: .user))
        #expect(notify == .failed(IslandAlerts.notificationsOffMessage))
        #expect(h.notifier.sent.isEmpty)
        feature.stop()
    }

    @Test func hiddenIslandAlertFailsWhenNotificationsAreNotAuthorized() async {
        h.notifier.isAuthorized = false
        h.settings.set(.islandVisible, false)
        let feature = h.makeFeature()
        feature.start()
        let alert = await h.verbs.run("ambient.alert", ["text": .text("Hi")], context: VerbContext(initiator: .user))
        #expect(alert == .failed(IslandAlerts.notificationsOffMessage))
        feature.stop()
    }

    @Test func systemNotifierOnlyPostsWhenAuthorized() {
        #expect(IslandSystemNotifier.allowsPosting(.authorized))
        #expect(IslandSystemNotifier.allowsPosting(.provisional))
        #expect(!IslandSystemNotifier.allowsPosting(.notDetermined))
        #expect(!IslandSystemNotifier.allowsPosting(.denied))
    }

    @Test func ambientNotifyPostsANotification() async {
        let feature = h.makeFeature()
        feature.start()
        let outcome = await h.verbs.run("ambient.notify", ["text": .text("Done"), "title": .text("Rule")],
                                        context: VerbContext(initiator: .user))
        #expect(outcome == .done(nil))
        #expect(h.notifier.sent.first?.title == "Rule")
        #expect(h.notifier.sent.first?.body == "Done")
        let missing = await h.verbs.run("ambient.notify", [:], context: VerbContext(initiator: .user))
        #expect(missing == .failed("Text is required"))
        feature.stop()
    }

    @Test func menuItemsAndSettingsView() {
        let feature = h.makeFeature()
        feature.start()
        #expect(feature.menuItems().isEmpty)
        #expect(feature.makeSettingsView() != nil)
        #expect(feature.commandProviders.isEmpty)
        feature.stop()
    }

    @Test func settingsModelFollowsTheStore() {
        let model = IslandSettingsModel(context: h.context)
        #expect(model.visible)
        #expect(!model.focusAvailable)
        #expect(!model.switchableKinds.contains(.focus))
        model.setEnabled(.clipboard, false)
        #expect(h.settings.get(.islandKindEnabled(.clipboard)) == false)
        #expect(!model.isEnabled(.clipboard))
        model.setDisplay(.all)
        #expect(model.display == .all)
        // Nit: a concrete name for the keep-awake switch, and explanations in footers.
        #expect(IslandKinds.title(.keepAwake) == "Quick controls")
        #expect(!IslandMenuBarSettingsView.notificationsFooter(.denied).contains("("))
        #expect(IslandMenuBarSettingsView.notificationsFooter(.denied).contains("System Settings > Notifications"))
    }

    @Test func aPinnedMetricShowsUnderItsTitleAndCanBeUnpinned() {
        let model = IslandSettingsModel(context: h.context)
        #expect(model.pinnedMetric == nil)
        h.settings.set(.islandRightGlyph, .metric("thermal.soc.max"))
        #expect(model.pinnedMetric == "thermal.soc.max")
        #expect(model.title(.metric("thermal.soc.max")) == h.hub.descriptor("thermal.soc.max")?.title)
        #expect(model.title(.metric("no.such")) == "no.such")
        model.unpinMetric()
        #expect(model.pinnedMetric == nil)
        #expect(h.settings.get(.islandRightGlyph) == IslandIdleGlyph.none)
    }

    @Test func brightnessIsASwitchableReadoutOnByDefault() {
        let model = IslandSettingsModel(context: h.context)
        #expect(model.switchableKinds.contains(.brightness))
        #expect(model.isEnabled(.brightness))
        #expect(IslandSettingsModel.readoutKinds == [.audio, .brightness])
        #expect(!model.activityKinds.contains(.brightness))
        model.setEnabled(.brightness, false)
        #expect(h.settings.get(.islandKindEnabled(.brightness)) == false)
    }
}

/// D18 (review finding 3): permission is asked only for an action the user started, never from
/// an automatic event; "not asked yet" and "turned off" read differently.
@MainActor @Suite struct NotificationPermissionTests {
    let notifier = RecordingNotifier()

    func alerts() -> IslandAlerts {
        IslandAlerts(activities: ActivityCenter(scheduler: ManualScheduler()), notifier: notifier, islandIsShowing: { false })
    }

    @Test func aUserActionAsksOnceAndThenPosts() async {
        notifier.state = .notAsked
        let failure = await alerts().post(title: "qalm", body: "Hi", initiator: .user)
        #expect(failure == nil)
        #expect(notifier.requests == 1)
        #expect(notifier.sent.map(\.body) == ["Hi"])
        _ = await alerts().post(title: "qalm", body: "Again", initiator: .user)
        #expect(notifier.requests == 1)                          // never asked twice
    }

    @Test func anAutomaticRunNeverPromptsAndSaysWhy() async {
        notifier.state = .notAsked
        let failure = await alerts().post(title: "qalm", body: "Hi", initiator: .automation(ruleID: "r"))
        #expect(failure == IslandAlerts.notificationsNotAskedMessage)
        #expect(!(failure ?? "").contains("System Settings"))   // nothing to turn on there yet
        #expect(notifier.requests == 0)
        #expect(notifier.sent.isEmpty)
    }

    @Test func turnedOffPointsToSystemSettings() async {
        notifier.state = .denied
        let failure = await alerts().post(title: "qalm", body: "Hi", initiator: .user)
        #expect(failure == IslandAlerts.notificationsOffMessage)
        #expect(failure?.contains("System Settings > Notifications") == true)
        #expect(notifier.requests == 0)                          // macOS would not ask again anyway
        notifier.state = .notAsked
        notifier.grantsOnRequest = false
        #expect(await alerts().post(title: "qalm", body: "Hi", initiator: .user) == IslandAlerts.notificationsOffMessage)
    }

    /// N6: Island Settings offers "Allow notifications" while macOS has not asked, so an
    /// automation's alert is not stuck until the user happens to run a verb by hand.
    @Test func settingsCanAskForNotifications() async {
        let h = IslandHarness()
        h.notifier.state = .notAsked
        let model = IslandSettingsModel(context: h.context, notifier: h.notifier)
        await model.refreshNotifications()
        #expect(model.notifications == .notAsked)
        await model.allowNotifications()
        #expect(h.notifier.requests == 1)
        #expect(model.notifications == .allowed)
        // Without a notifier there is nothing to show.
        let bare = IslandSettingsModel(context: h.context)
        await bare.refreshNotifications()
        #expect(bare.notifications == nil)
    }

    @Test func systemStatusesMapToAccess() {
        #expect(IslandSystemNotifier.access(for: .authorized) == .allowed)
        #expect(IslandSystemNotifier.access(for: .notDetermined) == .notAsked)
        #expect(IslandSystemNotifier.access(for: .denied) == .denied)
    }
}

/// E#8 nit: the readout menu's shortcut comes from the current binding.
@MainActor @Suite struct ReadoutMenuShortcutTests {
    @Test func theShortcutFollowsTheBinding() {
        let bound = HotkeyState.active(KeyCombo(keyCode: KeyCode.d, modifiers: [.control, .option]))
        let shortcut = MenuBarReadoutController.menuShortcut(for: bound)
        #expect(shortcut?.key == "d")
        #expect(shortcut?.modifiers == [.control, .option])
        #expect(MenuBarReadoutController.menuShortcut(for: .unbound) == nil)
        let rebound = HotkeyState.active(KeyCombo(keyCode: KeyCode.t, modifiers: [.command, .shift]))
        #expect(MenuBarReadoutController.menuShortcut(for: rebound)?.key == "t")
        #expect(MenuBarReadoutController.menuShortcut(for: .active(KeyCombo(keyCode: KeyCode.space, modifiers: [.control]))) == nil)
    }
}
