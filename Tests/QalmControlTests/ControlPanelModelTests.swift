import Foundation
import QalmCore
import Testing
@testable import QalmControl

@MainActor struct ControlPanelModelTests {
    func writes(_ h: ControlHarness, _ prefix: String) -> [String] { h.audio.writes.filter { $0.hasPrefix(prefix) } }

    // MARK: Snapshot and live values

    @Test func openReadsEveryController() {
        let h = ControlHarness()
        let model = h.openPanel()
        #expect(model.parts == [.audio, .keepAwake, .dim, .system])
        #expect(model.volume == 50)
        #expect(!model.outputMuted)
        #expect(model.outputs.map(\.name) == ["MacBook Air Speakers", "AirPods Pro"])
        #expect(model.currentOutput == 1)
        #expect(model.inputs.map(\.name) == ["AirPods Pro", "USB Mic"])
        #expect(model.keepAwake == .off)
        #expect(model.dimRows.map(\.display.name) == ["Built-in Display", "LG UltraFine"])
        #expect(!model.isDark)
        #expect(model.focus == .volume)
        #expect(h.audio.writes.isEmpty)       // opening writes nothing
    }

    @Test func liveSubscriptionIsHeldOnlyWhileOpen() {
        let h = ControlHarness()
        h.feature.start()
        #expect(h.hub.activeSubscriptions.isEmpty)
        let model = h.openPanel()
        #expect(h.hub.activeSubscriptions.map(\.ids) == [ControlPanelModel.liveMetrics])
        #expect(h.hub.activeSubscriptions.map(\.demand) == [.live])
        // A second show while open does not subscribe twice.
        h.feature.showPanel(.centered)
        #expect(h.hub.activeSubscriptions.count == 1)
        h.panel.close()
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(!model.hasSubscription)
        #expect(!model.isOpen)
        // Closed: controller changes do not re-read.
        _ = h.feature.audio.setVolume(percent: 20)
        #expect(model.volume == 50)
    }

    @Test func hubUpdatesReReadTheRealValue() {
        let h = ControlHarness()
        let model = h.openPanel()
        h.audio.state[FakeAudio.key(1, .output)]?.volume = 0.25     // the volume keys
        h.hub.publish("audio.output.volume", .number(25))
        #expect(model.volume == 25)
    }

    @Test func noSubscriptionWithoutTheAudioPart() {
        let h = ControlHarness()
        h.settings.set(.controlAudioEnabled, false)
        let model = h.openPanel()
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(model.parts == [.keepAwake, .dim, .system])
    }

    // MARK: Every control calls its controller once

    @Test func soundControls() throws {
        let h = ControlHarness()
        let model = h.openPanel()
        model.setVolume(40)
        #expect(writes(h, "volume") == ["volume.1.output=0.4"])
        #expect(model.volume == 40)
        model.setOutputMuted(true)
        #expect(writes(h, "mute") == ["mute.1.output=true"])
        #expect(model.outputMuted)
        let pods = try #require(model.outputs.last)
        model.selectOutput(pods)
        #expect(writes(h, "default") == ["default.output=3"])
        #expect(model.currentOutput == 3)
        let usb = try #require(model.inputs.first { $0.uid == "usb" })
        model.selectInput(usb)
        #expect(writes(h, "default") == ["default.output=3", "default.input=2"])
        model.setMicMuted(true)
        #expect(writes(h, "volume.2.input") == ["volume.2.input=0.0"])     // USB mic: gain 0
        #expect(model.micMuted)
    }

    @Test func keepAwakeControls() {
        let h = ControlHarness()
        let model = h.openPanel()
        #expect(model.displayToo)                 // the screen stays on by default
        model.setKeepAwake(true)
        #expect(h.assertions.acquireCount == 1)
        #expect(model.keepAwake == .on(display: true, until: nil))
        model.pickDuration(1)
        #expect(h.assertions.acquireCount == 2)
        #expect(model.keepAwake == .on(display: true, until: h.clock.now.addingTimeInterval(3600)))
        #expect(model.durationIndex == 1)
        model.setDisplayToo(false)
        #expect(!h.settings.get(.controlKeepAwakeDisplay))
        #expect(h.assertions.held == false)
        #expect(model.keepAwake == .on(display: false, until: h.clock.now.addingTimeInterval(3600)))
        model.setKeepAwake(false)
        #expect(!h.assertions.isHeld)
        #expect(model.keepAwake == .off)
        #expect(!model.displayToo)                // the setting, while off
    }

    @Test func durationSegmentFollowsAHoldStartedElsewhere() {
        let h = ControlHarness()
        h.feature.start()
        let soon = h.clock.now.addingTimeInterval(600)             // e.g. `awake 10m`: not "15 min"
        h.feature.keepAwake.start(display: false, until: soon)
        #expect(h.openPanel().durationIndex == ControlPanelModel.atTimeIndex)
        #expect(h.openPanel().untilTime == soon)
        // A hold to a time of day (from `awake until 17:00`) shows "Until…" at that time.
        let later = h.clock.now.addingTimeInterval(5 * 3600)
        h.feature.keepAwake.start(display: false, until: later)
        let model = h.openPanel()
        #expect(model.durationIndex == ControlPanelModel.atTimeIndex)
        #expect(model.untilTime == later)
    }

    @Test func dimControls() throws {
        let h = ControlHarness()
        let model = h.openPanel()
        let lg = try #require(model.dimRows.last).display
        model.setDim(40, on: lg)
        #expect(h.gamma.applyCount == 1)
        #expect(h.gamma.factors[2] == DimmingFeature.factor(percent: 40))
        #expect(model.dimRows.map(\.level) == [0, 40])
        model.setDim(0, on: lg)
        #expect(h.gamma.restoreCount == 1)
        #expect(model.dimRows.map(\.level) == [0, 0])
    }

    @Test func systemControls() async {
        let h = ControlHarness()
        let model = h.openPanel()
        await model.perform(.toggleDarkMode)
        #expect(h.scripts.ran == [SystemActions.darkModeScript])
        #expect(h.panel.isVisible)               // dark mode keeps the panel open

        await model.perform(.lock)
        #expect(h.keys.posted == [.lockScreen])
        #expect(!h.panel.isVisible)              // closed first, so ⌃⌘Q reaches the user's app

        h.openPanel()
        await model.perform(.sleep)
        #expect(h.processes.launched.map(\.0) == ["/usr/bin/pmset"])

        h.openPanel()
        h.scripts.outcomes[SystemActions.trashCountScript] = .ok("2")
        h.confirm.answer = false
        await model.perform(.emptyTrash)
        #expect(h.confirm.requests.count == 1)                       // the confirmation is kept
        #expect(!h.scripts.ran.contains(SystemActions.emptyTrashScript))
    }

    // MARK: Failure

    @Test func refusedVolumeSpringsBackAndPostsTheFailure() {
        let h = ControlHarness()
        let model = h.openPanel()
        h.audio.state[FakeAudio.key(1, .output)]?.volumeSettable = false
        model.setVolume(80)
        #expect(model.volume == 50)
        #expect(model.springBack == 1)
        #expect(model.status == .failure("This output has no volume control"))
        #expect(model.status?.style == .failure)
        #expect(model.status?.symbol == MetricState.warning.symbolName)
    }

    @Test func refusedKeepAwakeAndDimSpringBack() throws {
        let h = ControlHarness()
        let model = h.openPanel()
        h.assertions.refuse = true
        model.setKeepAwake(true)
        #expect(model.keepAwake == .off)
        #expect(model.status?.text == "macOS would not keep the Mac awake")
        h.gamma.refuse = true
        model.setDim(60, on: try #require(model.dimRows.first).display)
        #expect(model.dimRows.map(\.level) == [0, 0])
        #expect(model.status?.text == "Could not dim Built-in Display")
        #expect(model.springBack == 2)
    }

    @Test func refusedDarkModeShowsItsTitle() async {
        let h = ControlHarness()
        let model = h.openPanel()
        h.scripts.outcomes[SystemActions.darkModeScript] = .failed("boom")
        await model.perform(.toggleDarkMode)
        #expect(model.status == .failure("Could not toggle dark mode"))
    }

    @Test func failureClearsAfterItsTimeAndOnClose() async {
        let h = ControlHarness()
        h.feature.start()
        var services = h.feature.panelServices()
        services.sleep = { _ in }
        let model = ControlPanelModel(services: services)
        model.open()
        model.fail("Nope")
        #expect(model.status?.text == "Nope")
        for _ in 0..<100 where model.status != nil { await Task.yield() }
        #expect(model.status == nil)

        let held = h.openPanel()
        held.fail("Still here")
        h.panel.close()
        #expect(held.status == nil)
    }

    // MARK: Parts

    @Test func partsOffHideTheirModules() {
        let h = ControlHarness()
        let model = h.openPanel()
        h.settings.set(.controlDimEnabled, false)
        #expect(model.parts == [.audio, .keepAwake, .system])
        #expect(model.dimRows.isEmpty)
        #expect(!model.focusOrder.contains { if case .dim = $0 { true } else { false } })
        h.settings.set(.controlSystemEnabled, false)
        #expect(model.parts == [.audio, .keepAwake])
        h.settings.set(.controlAudioEnabled, false)
        #expect(model.parts == [.keepAwake])
        #expect(h.hub.activeSubscriptions.isEmpty)
        #expect(model.focus == .keepAwake)
    }

    // MARK: Keys

    @Test func digitsAndLettersNeverAct() async {
        let h = ControlHarness()
        let model = h.openPanel()
        model.onHandOff = { _ in }
        model.handle(.handOff("2"))
        #expect(h.audio.writes.filter { $0.hasPrefix("default") }.isEmpty)
        // Letters hand off to the command bar; nothing runs without ↩ or Space on a row.
        var handed: [String] = []
        model.onHandOff = { handed.append($0) }
        for letter in ["l", "d", "m", "M", "a"] { model.handle(.handOff(letter)) }
        #expect(handed == ["l", "d", "m", "M", "a"])
        #expect(!model.outputMuted && !model.micMuted && !model.keepAwake.isOn)
        #expect(h.scripts.ran.isEmpty && h.keys.posted.isEmpty)
    }

    @Test func arrowsMoveFocusAndAdjust() {
        let h = ControlHarness()
        let model = h.openPanel()
        #expect(model.focus == .volume)
        model.handle(.adjust(1))
        #expect(h.feature.audio.outputVolumePercent == 56)          // 50 + 6.25
        model.handle(.adjust(-4))
        #expect(h.feature.audio.outputVolumePercent == 31)          // 56.25 - 25
        model.handle(.move(-1))
        #expect(model.focus == .volume)                             // clamped at the top
        model.handle(.move(1))
        #expect(model.focus == .mute)
        model.handle(.activate)
        #expect(model.outputMuted)
        model.handle(.move(2))
        #expect(model.focus == .output("pods"))
        model.handle(.activate)
        #expect(model.currentOutput == 3)
    }

    @Test func adjustingDimDurationAndSystemFocus() throws {
        let h = ControlHarness()
        let model = h.openPanel(part: .dim)
        #expect(model.focus == .dim(1))
        model.handle(.adjust(4))
        #expect(h.feature.dimming.level(of: 1) == 40)
        model.handle(.activate)                                     // dimmed: Space turns it off
        #expect(h.feature.dimming.level(of: 1) == 0)

        model.focus = .duration
        model.handle(.adjust(-1))
        #expect(model.durationIndex == 1)
        #expect(model.keepAwake == .on(display: true, until: h.clock.now.addingTimeInterval(3600)))

        model.focus = .system(.toggleDarkMode)
        model.handle(.adjust(1))
        #expect(model.focus == .system(.lock))
        model.handle(.adjust(4))                                    // one button per press, ⇧ or not
        #expect(model.focus == .system(.sleep))
        model.handle(.move(1))
        #expect(model.focus == .system(.emptyTrash))
        model.handle(.move(1))
        #expect(model.focus == .system(.emptyTrash))               // clamped at the bottom
    }

    @Test func escAndLettersLeaveThePanel() {
        let h = ControlHarness()
        let model = h.openPanel()
        model.handle(.handOff("w"))
        #expect(!h.panel.isVisible)
        #expect(h.host.prefills.last == "w")
        h.openPanel()
        model.handle(.close)
        #expect(!h.panel.isVisible)
        #expect(!model.isOpen)
    }

    /// Esc is a user close: it fades out and hands focus back (`dismiss`); a hand-off or a system
    /// action closes from code (`close`) and leaves focus to the user's app or the command bar.
    @Test func escDismissesLikeAUserButHandOffsAndSystemActionsJustClose() {
        let h = ControlHarness()
        let model = h.openPanel()
        model.handle(.close)
        #expect(h.panel.dismissCount == 1)
        #expect(!h.panel.isVisible)
        h.openPanel()
        model.handle(.handOff("w"))
        #expect(h.panel.dismissCount == 1)
        #expect(h.panel.closeCount == 2)
    }

    @Test func actionBarDescribesTheFocusedControl() {
        let h = ControlHarness()
        let model = h.openPanel()
        #expect(model.focusTitle == "Sound · Volume")
        #expect(model.focusHints.first == KeyHint(keys: ["←", "→"], action: "Adjust"))
        model.focus = .system(.emptyTrash)
        #expect(model.focusTitle == "Empty Trash…")
        model.focus = .keepAwake
        #expect(model.focusHints.first?.action == "Toggle")
    }
}
