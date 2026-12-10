import AppKit
import QalmCore
import Testing
@testable import QalmControl

@MainActor @Suite struct ControlFeatureSmokeTests {
    @Test func declaresItsFeatureID() {
        #expect(ControlFeature.id == .control)
    }

    @Test func panelHotkeyIsUnboundAndToggles() throws {
        let h = ControlHarness()
        let descriptor = try #require(h.hotkeys.descriptors.first { $0.id == "control.panel" })
        #expect(descriptor.defaultCombo == nil)
        h.hotkeys.fire("control.panel")              // not started: ignored
        #expect(h.panel.shows.isEmpty)
        h.feature.start()
        h.hotkeys.fire("control.panel")
        #expect(h.panel.shows == [.nearMouse])
        #expect(h.feature.panelModel?.isOpen == true)
        h.hotkeys.fire("control.panel")
        #expect(!h.panel.isVisible)
        #expect(h.feature.panelModel?.isOpen == false)
    }

    @Test func controlsSoundAndDisplayCommandsOpenThePanelCentred() async throws {
        let h = ControlHarness()
        h.feature.start()
        let provider = h.provider("control.panel")
        for (query, title, focus) in [("controls", "Controls", ControlPanelModel.Focus.volume),
                                      ("sound", "Sound", .volume),
                                      ("display", "Display", .dim(1))] {
            let row = try #require(await rows(provider, query).first, "\(query)")
            #expect(row.title == title)
            #expect(isDismiss(await row.action(h.commandContext(query))))
            #expect(h.panel.shows.last == .centered)
            #expect(h.feature.panelModel?.focus == focus, "\(query)")
            h.panel.close()
        }
        #expect(h.host.hideCount == 3)
    }

    @Test func stopTearsThePanelDownAndLeavesNoSubscription() {
        let h = ControlHarness()
        h.openPanel()
        #expect(h.hub.activeSubscriptions.count == 1)
        h.feature.stop()
        #expect(h.panel.tearDownCount == 1)
        #expect(h.feature.panelModel == nil)
        #expect(h.hub.activeSubscriptions.isEmpty)
    }

    @Test func withEveryPartOffThePanelAndItsCommandsAreGone() async {
        let h = ControlHarness()
        h.openPanel()
        for part in ControlPart.allCases { h.settings.set(part.setting, false) }
        #expect(h.panel.tearDownCount == 1)
        #expect(h.feature.panelModel == nil)
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(await rows(h.provider("control.panel"), "controls").isEmpty)
        h.feature.showPanel(.centered)
        #expect(h.feature.panelModel == nil)
        h.settings.set(.controlSystemEnabled, true)
        #expect(await rows(h.provider("control.panel"), "controls").count == 1)
        #expect(await rows(h.provider("control.panel"), "sound").isEmpty)
    }

    @Test func controllerChangesReachTheOpenPanel() {
        let h = ControlHarness()
        let model = h.openPanel()
        h.feature.keepAwake.start(display: false, until: nil)
        #expect(model.keepAwake == .on(display: false, until: nil))
        _ = h.feature.dimming.set(30, on: h.gamma.displayList[1])
        #expect(model.dimRows.map(\.level) == [0, 30])
    }
}

@MainActor struct ControlFeatureTests {
    static let allVerbs = [
        "control.lock", "control.sleep", "control.toggleDarkMode", "control.emptyTrash",
        "control.keepAwake", "control.toggleKeepAwake", "control.keepAwakeOff",
        "control.setVolume", "control.setMute", "control.setMicMute", "control.setOutputDevice", "control.setInputDevice",
        "control.setDim",
    ]

    @Test func hotkeysAreDeclaredInInitWithoutDefaults() {
        let h = ControlHarness()
        #expect(h.hotkeys.descriptors.map(\.id.rawValue) == ["control.keepAwake", "control.micMute", "control.audioOutput", "control.dim", "control.panel"])
        #expect(h.hotkeys.descriptors.allSatisfy { $0.defaultCombo == nil && $0.feature == .control })
    }

    @Test func providersInOrder() {
        let h = ControlHarness()
        #expect(h.feature.commandProviders.map(\.id) == ["control.system", "control.awake", "control.audio", "control.dim", "control.panel"])
        #expect(h.feature.commandProviders.allSatisfy { $0.feature == .control })
    }

    @Test func verbsAreRegisteredOnStartAndRemovedOnStop() throws {
        let h = ControlHarness()
        #expect(h.verbs.verbs(of: .control).isEmpty)
        h.feature.start()
        #expect(h.verbs.verbs(of: .control).map(\.id) == Self.allVerbs)
        try VerbSignatureSync.check(h.verbs.verbs(of: .control), prefix: "control.")
        h.feature.stop()
        #expect(h.verbs.verbs(of: .control).isEmpty)
    }

    @Test func verbEffectClasses() {
        let h = ControlHarness()
        h.feature.start()
        for id in Self.allVerbs where id != "control.emptyTrash" {
            #expect(h.verbs.effect(of: id, [:]) == .benign, "\(id)")
        }
        #expect(h.verbs.effect(of: "control.emptyTrash", [:]) == .destructive)
    }

    @Test func verbsRun() async {
        let h = ControlHarness()
        h.feature.start()
        let user = VerbContext(initiator: .user)
        #expect(await h.verbs.run("control.setVolume", ["level": .number(30)], context: user) == .done("Volume 30%"))
        #expect(await h.verbs.run("control.setVolume", ["level": .number(130)], context: user) != .done("Volume 100%"))  // out of range: refused
        #expect(await h.verbs.run("control.setOutputDevice", ["name": .text("AirPods Pro")], context: user) == .done("Output: AirPods Pro"))
        #expect(await h.verbs.run("control.setMicMute", ["muted": .flag(true)], context: user) == .done("Mic muted"))
        #expect(await h.verbs.run("control.setMute", ["muted": .flag(true)], context: user) == .done("Output muted"))

        #expect(await h.verbs.run("control.keepAwake", ["duration": .duration(seconds: 600)], context: user)
                == .done("Keep awake for 10 minutes"))
        #expect(h.feature.keepAwake.state == .on(display: true, until: h.clock.now.addingTimeInterval(600)))
        #expect(await h.verbs.run("control.keepAwake", ["display": .flag(false)], context: user)
                == .done("Keep awake until turned off, screen can turn off"))
        #expect(h.assertions.held == false)
        #expect(await h.verbs.run("control.keepAwake", ["display": .flag(true)], context: user)
                == .done("Keep awake until turned off"))
        #expect(h.assertions.held == true)
        #expect(await h.verbs.run("control.keepAwakeOff", [:], context: user) == .done("Keep awake off"))
        #expect(!h.assertions.isHeld)

        #expect(await h.verbs.run("control.setDim", ["level": .number(50)], context: user) == .done("Built-in Display dimmed 50%"))
        #expect(await h.verbs.run("control.setDim", ["level": .number(40), "display": .text("lg")], context: user)
                == .done("LG UltraFine dimmed 40%"))
        #expect(await h.verbs.run("control.setDim", ["level": .number(0)], context: user) == .done("Dimming off"))
        #expect(h.gamma.factors.isEmpty)
    }

    @Test func aKeepAwakeDurationOutOfRangeIsRefusedNeverHeldForGood() async {
        let h = ControlHarness()
        h.feature.start()
        let rule = VerbContext(initiator: .automation(ruleID: "r"))
        let week: TimeInterval = 604_800
        for bad in [Double.nan, .infinity, -.infinity, 1e300, week + 1, 0, -5] {
            let result = await h.verbs.run("control.keepAwake", ["duration": .duration(seconds: bad)], context: rule)
            #expect(result == .failed("Keep awake can last from 1 second to 7 days"), "\(bad)")
            #expect(!h.feature.keepAwake.isOn, "\(bad)")
        }
        _ = await h.verbs.run("control.keepAwake", ["duration": .duration(seconds: week)], context: rule)
        #expect(h.feature.keepAwake.state == .on(display: true, until: h.clock.now.addingTimeInterval(week)))
        _ = await h.verbs.run("control.keepAwake", ["duration": .duration(seconds: 0.2)], context: rule)
        #expect(h.feature.keepAwake.state == .on(display: true, until: h.clock.now.addingTimeInterval(1)))
        #expect(ControlFeature.longestAwake == week)
    }

    @Test func emptyTrashVerbDoesNotConfirm() async {
        let h = ControlHarness()
        h.feature.start()
        h.scripts.outcomes[SystemActions.trashCountScript] = .ok("2")
        let outcome = await h.verbs.run("control.emptyTrash", [:], context: VerbContext(initiator: .automation(ruleID: "r")))
        #expect(outcome == .done(nil))
        #expect(h.confirm.requests.isEmpty)
        #expect(h.scripts.ran.last == SystemActions.emptyTrashScript)
    }

    @Test func switchingAPartOffRemovesItsCommandsAndVerbsAndReleasesItsState() async {
        let h = ControlHarness()
        h.feature.start()
        h.feature.keepAwake.start(display: false, until: nil)
        _ = h.feature.audio.setMicMuted(true)
        _ = h.feature.dimming.set(50, on: h.gamma.displayList[0])

        h.settings.set(.controlKeepAwakeEnabled, false)
        #expect(!h.assertions.isHeld)
        #expect(await rows(h.provider("control.awake"), "awake 1h").isEmpty)
        #expect(h.verbs.verb("control.keepAwake") == nil)
        #expect(h.verbs.verb("control.setVolume") != nil)

        h.settings.set(.controlAudioEnabled, false)
        #expect(h.audio.state[FakeAudio.key(3, .input)]?.muted == false)
        #expect(await rows(h.provider("control.audio"), "output").isEmpty)
        #expect(h.verbs.verb("control.setVolume") == nil)

        h.settings.set(.controlDimEnabled, false)
        #expect(h.gamma.factors.isEmpty)
        #expect(await rows(h.provider("control.dim"), "dim 50").isEmpty)
        #expect(h.verbs.verb("control.setDim") == nil)

        h.settings.set(.controlSystemEnabled, false)
        #expect(await rows(h.provider("control.system"), "lock").isEmpty)
        #expect(h.verbs.verb("control.lock") == nil)
        #expect(h.verbs.verbs(of: .control).isEmpty)

        h.settings.set(.controlAudioEnabled, true)
        #expect(await rows(h.provider("control.audio"), "output").count == 2)
        #expect(h.verbs.verb("control.setVolume") != nil)
    }

    @Test func aVerbOfASwitchedOffPartFailsEvenIfHeld() async {
        let h = ControlHarness()
        h.feature.start()
        let verb = h.verbs.verb("control.setVolume")!
        h.settings.set(.controlAudioEnabled, false)
        #expect(await verb.run(["level": .number(10)], VerbContext(initiator: .user)) == .failed("feature is off"))
    }

    @Test func stopReleasesEverything() {
        let h = ControlHarness()
        h.feature.start()
        h.feature.keepAwake.start(display: true, until: nil)
        _ = h.feature.audio.setMicMuted(true)
        _ = h.feature.dimming.set(80, on: h.gamma.displayList[1])
        h.feature.stop()
        #expect(!h.assertions.isHeld)
        #expect(h.audio.state[FakeAudio.key(3, .input)]?.muted == false)
        #expect(h.gamma.factors.isEmpty)
        #expect(h.gamma.restoreCount == 1)
        #expect(h.activities.current.isEmpty)
        #expect(h.settings.observerCount("control.audio.enabled") == 0)
    }

    @Test func hotkeys() {
        let h = ControlHarness()
        h.hotkeys.fire("control.keepAwake")          // not started: ignored
        #expect(!h.feature.keepAwake.isOn)
        h.feature.start()
        h.hotkeys.fire("control.keepAwake")
        #expect(h.feature.keepAwake.isOn)
        h.hotkeys.fire("control.keepAwake")
        #expect(!h.feature.keepAwake.isOn)
        h.hotkeys.fire("control.micMute")
        #expect(h.feature.audio.isMicMuted)
        h.hotkeys.fire("control.audioOutput")
        #expect(h.host.prefills.last == "output ")
        h.hotkeys.fire("control.dim")
        #expect(h.feature.dimming.level(of: 1) == DimmingFeature.defaultLevel)
        h.hotkeys.fire("control.dim")
        #expect(!h.feature.dimming.isDimmed)
        h.settings.set(.controlKeepAwakeEnabled, false)
        h.hotkeys.fire("control.keepAwake")
        #expect(!h.feature.keepAwake.isOn)
    }

    @Test func batteryAutoReleasePostsANotice() {
        let h = ControlHarness()
        h.feature.start()
        h.feature.keepAwake.start(display: false, until: nil)
        h.battery.set(onBattery: true, percent: 14)
        #expect(!h.feature.keepAwake.isOn)
        #expect(h.notices.shown.last?.id == "control.keepAwake.battery")
    }

    @Test func batteryFloorSettingIsLive() {
        let h = ControlHarness()
        h.feature.start()
        h.feature.keepAwake.start(display: false, until: nil)
        h.battery.isOnBattery = true
        h.battery.percent = 25
        h.settings.set(.controlKeepAwakeBatteryFloor, 30)
        #expect(!h.feature.keepAwake.isOn)
    }

    /// The cheat sheet tells people to type these words: some real provider must answer to each.
    @Test func everyControlHotkeyHasACommandBarWordAProviderAnswers() async throws {
        let h = ControlHarness()
        h.feature.start()
        defer { h.feature.stop() }
        for descriptor in h.hotkeys.descriptors {
            let word = try #require(CheatSheet.commandBarWord(for: descriptor.id))
            var found = false
            for provider in h.feature.commandProviders {
                for await items in provider.results(for: CommandQuery(text: word, sequence: 1)) where !items.isEmpty {
                    found = true
                }
            }
            #expect(found, "\(descriptor.id): \(word)")
        }
    }

    @Test func menuItems() {
        let h = ControlHarness()
        #expect(h.feature.menuItems().isEmpty)          // not running
        h.feature.start()
        var items = h.feature.menuItems()
        #expect(items.map(\.title) == ["Controls", "Keep Awake"])
        #expect(items.last?.state == .off)
        h.feature.keepAwake.start(display: false, until: nil)
        _ = h.feature.dimming.set(30, on: h.gamma.displayList[0])
        items = h.feature.menuItems()
        #expect(items.map(\.title) == ["Controls", "Keep Awake", "Turn Off Dimming"])
        #expect(items[1].state == .on)
        // Every item has a symbol, so the menu lines up.
        #expect(items.allSatisfy { $0.image != nil })
    }

    @Test func settingsViewExists() {
        let h = ControlHarness()
        #expect(h.feature.makeSettingsView() != nil)
    }

    @Test func keepAwakeOptionsFollowTheirSwitch() {
        let h = ControlHarness()
        h.feature.start()
        _ = h.feature.makeSettingsView()
        #expect(h.feature.model.keepAwakeEnabled)
        h.settings.set(.controlKeepAwakeEnabled, false)
        #expect(!h.feature.model.keepAwakeEnabled)
        h.settings.set(.controlKeepAwakeEnabled, true)
        #expect(h.feature.model.keepAwakeEnabled)
    }

    @Test func settingsWordingIsPlain() {
        #expect(ControlSettingsView.untilExample(locale: Locale(identifier: "en_US")) == "5pm")
        #expect(ControlSettingsView.untilExample(locale: Locale(identifier: "en_GB")) == "17:00")
        #expect(ControlSettingsView.keepAwakeFooter(locale: Locale(identifier: "en_US")).contains("awake until 5pm"))
        for text in [ControlSettingsView.keepAwakeFooter(locale: Locale(identifier: "en_US")),
                     ControlSettingsView.audioFooter, ControlSettingsView.dimFooter] {
            #expect(text.first?.isUppercase == true, "\(text)")
            #expect(!text.contains("pixel values"))
            #expect(!text.contains(" %"))
        }
        // Every time the bar shows parses back to a time of day.
        #expect(DurationParser.clockTime("5pm") != nil && DurationParser.clockTime("17:00") != nil)
    }

    /// Sensors switched off or on: the shell swaps the hub, and Control keeps every hold.
    @Test func switchingSensorsKeepsEveryHoldAndMovesSubscriptionsToTheNewHub() throws {
        // A mic left at gain 0 by a crash and unplugged since: recovery waits on the hub.
        let h = ControlHarness(micGainStore: InMemoryMicGainStore(["gone-mic": 0.5]))
        h.feature.start()
        h.feature.keepAwake.start(display: true, until: nil)
        _ = h.feature.audio.setMicMuted(true)
        _ = h.feature.dimming.set(40, on: h.gamma.displayList[0])
        h.feature.showPanel(.centered)
        let model = try #require(h.feature.panelModel)
        model.focus = .micMute
        #expect(h.hub.activeSubscriptions.count == 2)                // mic recovery and the open panel

        let newHub = FakeSensorHub()
        h.context.sensors = newHub                                   // the shell swaps the hub first
        h.settings.set(.featureEnabled(.sensors), !h.settings.get(.featureEnabled(.sensors)))

        #expect(h.assertions.isHeld)
        #expect(h.feature.keepAwake.isOn)
        #expect(h.audio.state[FakeAudio.key(3, .input)]?.muted == true)
        #expect(h.feature.audio.micMutedByQalm == .muteControl(uid: "pods"))
        #expect(h.activities.isLive(AudioController.micActivityID))
        #expect(h.feature.dimming.level(of: 1) == 40)
        #expect(h.gamma.restoreCount == 0 && h.gamma.restoredDisplays.isEmpty)
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(newHub.activeSubscriptions.count == 2)
        #expect(model.isOpen && h.panel.isVisible)
        #expect(model.focus == .micMute)
    }

    /// The real wiring, not the controller alone: the first mic, muted by gain, is unplugged; the
    /// user mutes the built-in one; the first mic's level comes back when the hub sees it return.
    @Test func aFirstMicUnpluggedWhileMutedGetsItsLevelBackThroughTheFeature() {
        let store = InMemoryMicGainStore()
        let h = ControlHarness(micGainStore: store)
        h.audio.defaults[.input] = 2                                 // USB mic, muted by gain
        h.feature.start()
        #expect(h.hub.activeSubscriptions.isEmpty)                   // nothing waits at launch
        _ = h.feature.audio.setMicMuted(true)
        let usb = h.audio.deviceList.remove(at: 1)                   // unplugged
        h.audio.defaults[.input] = 3
        _ = h.feature.audio.setMicMuted(true)                        // the AirPods
        #expect(store.load()["usb"] == 0.6)
        #expect(h.hub.activeSubscriptions.map(\.ids) == [["audio.input.device"]])

        h.audio.deviceList.insert(usb, at: 1)                        // plugged back in
        h.hub.publish("audio.input.device", .text("USB Mic"))
        #expect(h.audio.state[FakeAudio.key(2, .input)]?.volume == 0.6)
        #expect(store.load()["usb"] == nil)
        #expect(h.feature.audio.micMutedByQalm == .muteControl(uid: "pods"))
        #expect(h.hub.activeSubscriptions.isEmpty)                   // dropped once nothing waits
    }

    @Test func aHubSwapWhileStoppedDoesNothing() {
        let h = ControlHarness(micGainStore: InMemoryMicGainStore(["gone-mic": 0.5]))
        h.feature.start()
        h.feature.stop()
        let newHub = FakeSensorHub()
        h.context.sensors = newHub
        h.settings.set(.featureEnabled(.sensors), !h.settings.get(.featureEnabled(.sensors)))
        #expect(newHub.activeSubscriptions.isEmpty)
        #expect(h.hub.activeSubscriptions.isEmpty)
    }

    @Test func settingDefaults() {
        #expect(SettingKey<Bool>.controlSystemEnabled.defaultValue)
        #expect(SettingKey<Bool>.controlKeepAwakeEnabled.defaultValue)
        #expect(SettingKey<Bool>.controlAudioEnabled.defaultValue)
        #expect(SettingKey<Int>.controlKeepAwakeBatteryFloor.defaultValue == 15)
        #expect(SettingKey<Int>.controlKeepAwakeBatteryFloor.name == "control.keepAwake.batteryFloor")
        #expect(SettingKey<Bool>.controlDimEnabled.name == "control.dim.enabled")
    }
}
