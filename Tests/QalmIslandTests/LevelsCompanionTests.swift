import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

@MainActor private final class FakePresenter: LevelsPresenting {
    var shows: [(readout: LevelsReadout, frame: CGRect, entrance: Bool)] = []
    var hides = 0
    func show(_ readout: LevelsReadout, frame: CGRect, entrance: Bool) { shows.append((readout, frame, entrance)) }
    func hide() { hides += 1 }
}

@MainActor private struct Rig {
    let hub = FakeSensorHub()
    let settings = InMemorySettings()
    let scheduler = ManualScheduler()
    let presenter = FakePresenter()
    let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
    var windows: [HUDLocator.Window] = []
    let companion: LevelsCompanion

    init(windows: [HUDLocator.Window] = [], seed: Bool = true) {
        self.windows = windows
        let box = windows
        let screen = self.screen
        companion = LevelsCompanion(hub: hub, settings: settings, dependencies: .init(
            scheduler: scheduler, windows: { box }, screen: { screen }, presenter: presenter))
        if seed {
            // The current state the hub holds: never a change.
            // One sample: every reading carries the same date, as the hub's do.
            let now = Date()
            hub.publish([MetricReading(id: LevelsCompanion.volume, value: .number(40), date: now),
                         MetricReading(id: LevelsCompanion.volumeDB, value: .number(-20), date: now),
                         MetricReading(id: LevelsCompanion.muted, value: .flag(false), date: now),
                         MetricReading(id: LevelsCompanion.device, value: .text("MacBook Air Speakers"), date: now),
                         MetricReading(id: LevelsCompanion.brightness, value: .vector([190, 65, 0]), date: now)])
        }
        companion.start()
    }
}

private let hudWindow = HUDLocator.Window(owner: "Control Center", layer: 2005,
                                          bounds: CGRect(x: 1098, y: 0, width: 352, height: 152), onScreen: true, alpha: 1)

@MainActor @Suite struct LevelsFormatTests {
    @Test func builtInSpeakersShowDecibelsPercentAndName() {
        let r = LevelsFormat.volume(percent: 45, decibels: -18.2, muted: false, device: "MacBook Air Speakers")
        #expect(r?.text == "\u{2212}18 dB · 45% · MacBook Air Speakers")
        #expect(r?.detail == nil)
    }

    @Test func bluetoothWithoutDecibelsSaysSoAndNeverFakesThem() {
        let r = LevelsFormat.volume(percent: 45, decibels: nil, muted: false, device: "AirPods Pro")
        #expect(r?.text == "45% · AirPods Pro")
        #expect(r?.detail == "dB not reported by this device")
    }

    @Test func fixedVolumeDevice() {
        let r = LevelsFormat.volume(percent: nil, decibels: nil, muted: false, device: "LG TV (HDMI)")
        #expect(r?.text == "LG TV (HDMI)")
        #expect(r?.detail == "Volume set on the device")
        #expect(r?.level == nil)
    }

    @Test func muted() {
        let r = LevelsFormat.volume(percent: 45, decibels: -18, muted: true, device: "AirPods Pro")
        #expect(r?.text == "Muted · AirPods Pro")
        #expect(r?.level == 0)
    }

    @Test func builtInRealNitsVersusEstimate() {
        #expect(LevelsFormat.brightness(nits: 312.4, estimated: false, percent: 62)?.text == "312 nits · 62%")
        #expect(LevelsFormat.brightness(nits: 312.4, estimated: true, percent: 62)?.text == "≈ 312 nits · 62%")
    }

    @Test func externalWithoutNitsShowsPercentOnlyAndUnreadableShowsNothing() {
        #expect(LevelsFormat.brightness(nits: nil, estimated: false, percent: 40)?.text == "40%")
        #expect(LevelsFormat.brightness(nits: nil, estimated: false, percent: nil) == nil)
    }

    @Test func keyboardBacklightPercent() {
        #expect(LevelsFormat.keyboard(percent: 37.6)?.text == "38%")
        #expect(LevelsFormat.keyboard(percent: nil) == nil)
    }
}

@MainActor @Suite struct LevelsCompanionTests {
    @Test func hudFoundPlacesThePillUnderItsGlass() {
        let rig = Rig(windows: [hudWindow])
        rig.hub.publish(LevelsCompanion.volume, .number(45))
        let frame = rig.presenter.shows.last?.frame
        #expect(frame == CGRect(x: 1122, y: 136, width: 304, height: HUDLocator.pillHeight))
        #expect(rig.scheduler.pending == 1)   // the hide only: no re-locate when found
    }

    @Test func hudNotFoundFallsBackToTheUsualPlaceAndLooksOnceMore() {
        let rig = Rig(windows: [HUDLocator.Window(owner: "Control Center", layer: 25,
                                                  bounds: CGRect(x: 1200, y: 0, width: 40, height: 33), onScreen: true, alpha: 1)])
        rig.hub.publish(LevelsCompanion.volume, .number(45))
        let usual = HUDLocator.pillFrame(hud: HUDLocator.usualHUD(screen: rig.screen), screen: rig.screen)
        #expect(rig.presenter.shows.last?.frame == usual)
        #expect(rig.scheduler.pending == 2)
        rig.scheduler.advance(by: LevelsCompanion.relocateDelay)
        #expect(rig.scheduler.pending == 1)
    }

    @Test func eachVolumeCase() {
        let rig = Rig()
        rig.hub.publish(LevelsCompanion.volume, .number(45))
        #expect(rig.presenter.shows.last?.readout.text == "\u{2212}20 dB · 45% · MacBook Air Speakers")
        rig.hub.publish(LevelsCompanion.muted, .flag(true))
        #expect(rig.presenter.shows.last?.readout.text == "Muted · MacBook Air Speakers")
    }

    @Test func deviceSwitchShowsTheNewDeviceWithoutTheOldLevels() {
        let rig = Rig()
        let later = Date().addingTimeInterval(5)
        rig.hub.publish([MetricReading(id: LevelsCompanion.device, value: .text("AirPods Pro"), date: later)])
        // The old speakers' 40 % / −20 dB are older than the switch: not shown as the AirPods'.
        #expect(rig.presenter.shows.last?.readout.text == "AirPods Pro")
        #expect(rig.presenter.shows.last?.readout.detail == "Volume set on the device")
        rig.hub.publish([MetricReading(id: LevelsCompanion.volume, value: .number(30), date: later.addingTimeInterval(0.1))])
        #expect(rig.presenter.shows.last?.readout.text == "30% · AirPods Pro")
        #expect(rig.presenter.shows.last?.readout.detail == "dB not reported by this device")
    }

    @Test func brightnessRealAndEstimated() {
        let rig = Rig()
        rig.hub.publish(LevelsCompanion.brightness, .vector([215, 71.25, 0]))
        #expect(rig.presenter.shows.last?.readout.text == "215 nits · 71%")
        rig.hub.publish(LevelsCompanion.brightness, .vector([240, 77.5, 1]))
        #expect(rig.presenter.shows.last?.readout.text == "≈ 240 nits · 78%")
    }

    @Test func theCurrentStateIsNeverShown() {
        let rig = Rig(seed: false)
        rig.hub.publish(LevelsCompanion.brightness, .vector([190, 65, 0]))   // first value: baseline
        rig.hub.publish(LevelsCompanion.volume, .number(40))
        #expect(rig.presenter.shows.isEmpty)
    }

    @Test func rapidRepeatsMakeOneEntranceAndUpdateInPlace() {
        let rig = Rig()
        for (i, v) in [45.0, 50, 55, 60].enumerated() {
            rig.hub.publish(LevelsCompanion.volume, .number(v))
            rig.scheduler.advance(by: 0.3)
            #expect(rig.presenter.shows.last?.entrance == (i == 0))
        }
        #expect(rig.companion.entrances == 1)
        #expect(rig.presenter.hides == 0)
        rig.scheduler.advance(by: LevelsCompanion.lifetime)
        #expect(rig.presenter.hides == 1)
        rig.hub.publish(LevelsCompanion.volume, .number(65))
        #expect(rig.companion.entrances == 2)
    }

    @Test func idleHoldsNoTimerOrWork() {
        let rig = Rig()
        #expect(rig.scheduler.pending == 0)
        #expect(rig.hub.activeSubscriptions.count == 1)
        #expect(rig.hub.activeSubscriptions.first?.demand == .event)
        rig.hub.publish(LevelsCompanion.volume, .number(45))
        rig.scheduler.advance(by: LevelsCompanion.lifetime + 0.01)
        #expect(rig.scheduler.pending == 0)
        #expect(rig.companion.pendingOneShots == 0)
        #expect(!rig.companion.isShowing)
    }

    @Test func switchOffOrIslandPlacementUnsubscribes() {
        let rig = Rig()
        #expect(rig.companion.isSubscribed)
        rig.settings.set(.levelsPlacement, .island)
        #expect(!rig.companion.isSubscribed)
        rig.settings.set(.levelsPlacement, .nextToHUD)
        #expect(rig.companion.isSubscribed)
        rig.settings.set(.levelsCompanionEnabled, false)
        #expect(!rig.companion.isSubscribed)
        rig.hub.publish(LevelsCompanion.volume, .number(45))
        #expect(rig.presenter.shows.isEmpty)
    }

    @Test func onByDefaultNextToThePopUp() {
        let settings = InMemorySettings()
        #expect(settings.get(.levelsCompanionEnabled))
        #expect(settings.get(.levelsPlacement) == .nextToHUD)
    }
}
