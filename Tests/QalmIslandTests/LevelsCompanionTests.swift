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

@MainActor private final class WindowBox {
    var windows: [HUDLocator.Window] = []
}

@MainActor private struct Rig {
    let hub: FakeSensorHub
    let settings: InMemorySettings
    let scheduler = ManualScheduler()
    let presenter = FakePresenter()
    let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
    let box = WindowBox()
    let companion: LevelsCompanion

    init(windows: [HUDLocator.Window] = [], seed: Bool = true, hub: FakeSensorHub = FakeSensorHub(),
         settings: InMemorySettings = InMemorySettings()) {
        self.hub = hub
        self.settings = settings
        box.windows = windows
        let box = self.box, screen = self.screen, scheduler = self.scheduler
        companion = LevelsCompanion(hub: hub, settings: settings, dependencies: .init(
            scheduler: scheduler, clock: { scheduler.now }, windows: { box.windows }, screen: { screen },
            presenter: presenter))
        if seed {
            // One sample: every reading carries the same date, as the hub's do.
            let now = Date()
            hub.publish([MetricReading(id: LevelsCompanion.volume, value: .number(37.5), date: now),
                         MetricReading(id: LevelsCompanion.volumeDB, value: .number(-20), date: now),
                         MetricReading(id: LevelsCompanion.muted, value: .flag(false), date: now),
                         MetricReading(id: LevelsCompanion.device, value: .text("MacBook Air Speakers"), date: now),
                         MetricReading(id: LevelsCompanion.brightness, value: .vector([190, 65, 0]), date: now)])
        }
        companion.start()
    }

    /// Publishes and lets the pill's next-turn presentation run.
    func publish(_ id: MetricID, _ value: MetricValue, date: Date = Date()) {
        hub.publish([MetricReading(id: id, value: value, date: date)])
        scheduler.advance(by: 0)
    }
}

/// The visible pop-up (glass only, under the menu bar) and the hidden container decoy.
private let hudWindow = HUDLocator.Window(bundleID: "com.apple.controlcenter", layer: 2005,
                                          bounds: CGRect(x: 1122, y: 40, width: 304, height: 60), onScreen: true, alpha: 1)
private let decoy = HUDLocator.Window(bundleID: "com.apple.controlcenter", layer: 2005,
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
    @Test func hudFoundPlacesThePillUnderItAndCachesTheFrame() {
        let rig = Rig(windows: [decoy, hudWindow])
        rig.publish(LevelsCompanion.volume, .number(43.75))
        #expect(rig.presenter.shows.last?.frame == CGRect(x: 1122, y: 108, width: 304, height: HUDLocator.pillHeight))
        #expect(rig.scheduler.pending == 1)   // the hide only: no re-locate when found
        rig.publish(LevelsCompanion.volume, .number(50))   // a held key: no new list copy
        #expect(rig.companion.windowReads == 1)
    }

    @Test func theHiddenContainerOrAnotherOwnerIsNeverThePopUp() {
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        var other = hudWindow
        other.bundleID = "com.example.app"
        #expect(HUDLocator.hud(in: [decoy, other], screen: screen) == nil)
        var low = hudWindow
        low.bounds.origin.y = 600   // not near the top of the menu-bar display
        #expect(HUDLocator.hud(in: [low], screen: screen) == nil)
        #expect(HUDLocator.hud(in: [decoy, hudWindow], screen: screen) == hudWindow.bounds)
    }

    @Test func hudNotFoundFallsBackToTheUsualPlaceAndLooksOnceMore() {
        let rig = Rig(windows: [decoy])
        rig.publish(LevelsCompanion.volume, .number(43.75))
        let usual = HUDLocator.pillFrame(glass: HUDLocator.usualGlass(screen: rig.screen), screen: rig.screen)
        #expect(rig.presenter.shows.last?.frame == usual)
        #expect(rig.scheduler.pending == 2)
        rig.box.windows = [decoy, hudWindow]   // the pop-up finished animating in
        rig.scheduler.advance(by: LevelsCompanion.relocateDelay)
        #expect(rig.presenter.shows.last?.frame.minY == 108)
        #expect(rig.scheduler.pending == 1)
    }

    @Test func eachVolumeCase() {
        let rig = Rig()
        rig.publish(LevelsCompanion.volume, .number(43.75))
        #expect(rig.presenter.shows.last?.readout.text == "\u{2212}20 dB · 44% · MacBook Air Speakers")
        rig.publish(LevelsCompanion.muted, .flag(true))
        #expect(rig.presenter.shows.last?.readout.text == "Muted · MacBook Air Speakers")
    }

    @Test func anotherAppSettingTheVolumeShowsNoPill() {
        let rig = Rig()
        rig.publish(LevelsCompanion.volume, .number(40.2))   // not a whole key step
        rig.publish(LevelsCompanion.volume, .number(41))     // an app easing it
        #expect(rig.presenter.shows.isEmpty)
        #expect(LevelsCompanion.isKeyStep(from: 41, to: 47.25))
        #expect(LevelsCompanion.isKeyStep(from: 50, to: 50 + 100.0 / 64))
        #expect(!LevelsCompanion.isKeyStep(from: 50, to: 50.5))
    }

    @Test func deviceSwitchShowsTheNewDeviceWithoutTheOldLevelsAndIgnoresTheStorm() {
        let rig = Rig()
        let later = Date().addingTimeInterval(5)
        rig.publish(LevelsCompanion.device, .text("AirPods Pro"), date: later)
        #expect(rig.presenter.shows.last?.readout.text == "AirPods Pro")
        #expect(rig.presenter.shows.last?.readout.detail == "Volume set on the device")
        rig.publish(LevelsCompanion.volume, .number(30), date: later.addingTimeInterval(0.1))
        #expect(rig.presenter.shows.last?.readout.text == "30% · AirPods Pro")
        #expect(rig.presenter.shows.last?.readout.detail == "dB not reported by this device")
        #expect(rig.companion.entrances == 1)
        rig.scheduler.advance(by: LevelsCompanion.lifetime)
        // The connect storm goes on: another switch and a level within 2 s start nothing.
        rig.publish(LevelsCompanion.device, .text("MacBook Air Speakers"), date: later.addingTimeInterval(0.2))
        rig.publish(LevelsCompanion.volume, .number(25), date: later.addingTimeInterval(0.3))
        #expect(rig.companion.entrances == 1)
    }

    @Test func brightnessRealAndEstimated() {
        let rig = Rig()
        rig.publish(LevelsCompanion.brightness, .vector([215, 71.25, 0]))
        #expect(rig.presenter.shows.last?.readout.text == "215 nits · 71%")
        rig.publish(LevelsCompanion.brightness, .vector([240, 77.5, 1]))
        #expect(rig.presenter.shows.last?.readout.text == "≈ 240 nits · 78%")
    }

    @Test func theCurrentStateIsNeverShown() {
        let rig = Rig(seed: false)
        rig.publish(LevelsCompanion.brightness, .vector([190, 65, 0]))   // first value: baseline
        rig.publish(LevelsCompanion.volume, .number(40))
        #expect(rig.presenter.shows.isEmpty)
    }

    @Test func aRediscoveryWithADriftedValueShowsNoPill() {
        // A display plugged in: the hub re-delivers current values, then the catalogue changes.
        let rig = Rig()
        rig.hub.publish(LevelsCompanion.brightness, .vector([170, 62, 0]))
        rig.hub.catalog = []
        rig.scheduler.advance(by: 0)
        #expect(rig.presenter.shows.isEmpty)
        rig.publish(LevelsCompanion.brightness, .vector([200, 68.75, 0]))   // a real change after it
        #expect(rig.presenter.shows.count == 1)
    }

    @Test func rapidRepeatsMakeOneEntranceAndUpdateInPlace() {
        let rig = Rig()
        for (i, v) in [43.75, 50, 56.25, 62.5].enumerated() {
            rig.publish(LevelsCompanion.volume, .number(v))
            rig.scheduler.advance(by: 0.3)
            #expect(rig.presenter.shows.last?.entrance == (i == 0))
        }
        #expect(rig.companion.entrances == 1)
        #expect(rig.presenter.hides == 0)
        rig.scheduler.advance(by: LevelsCompanion.lifetime)
        #expect(rig.presenter.hides == 1)
        rig.publish(LevelsCompanion.volume, .number(68.75))
        #expect(rig.companion.entrances == 2)
    }

    @Test func idleHoldsNoTimerOrWork() {
        let rig = Rig()
        #expect(rig.scheduler.pending == 0)
        #expect(rig.hub.activeSubscriptions.count == 1)
        #expect(rig.hub.activeSubscriptions.first?.demand == .event)
        rig.publish(LevelsCompanion.volume, .number(43.75))
        rig.scheduler.advance(by: LevelsCompanion.lifetime + 0.01)
        #expect(rig.scheduler.pending == 0)
        #expect(rig.companion.pendingOneShots == 0)
        #expect(!rig.companion.isShowing)
        #expect(rig.companion.windowReads == 2)   // the entrance and the one re-look, nothing since
    }

    @Test func islandOrOffPlacementUnsubscribes() {
        let rig = Rig()
        #expect(rig.companion.isSubscribed)
        rig.settings.set(.levelsPlacement, .island)
        #expect(!rig.companion.isSubscribed)
        rig.settings.set(.levelsPlacement, .nextToHUD)
        #expect(rig.companion.isSubscribed)
        rig.settings.set(.levelsPlacement, .off)
        #expect(!rig.companion.isSubscribed)
        rig.publish(LevelsCompanion.volume, .number(43.75))
        #expect(rig.presenter.shows.isEmpty)
    }

    @Test func atDefaultsOneKeyPressShowsExactlyOneQalmReadout() {
        #expect(InMemorySettings().get(.levelsPlacement) == .nextToHUD)
        let h = IslandHarness()
        h.system.addStatusItem(x: 1001)
        h.system.menuEdge = IslandMenuEdge(maxX: 300, cgY: 0)
        let controller = h.makeController()
        controller.start()
        let rig = Rig(hub: h.hub, settings: h.settings)
        h.scheduler.advance(by: 1)
        rig.publish(LevelsCompanion.volume, .number(43.75))
        rig.publish(LevelsCompanion.brightness, .vector([215, 71.25, 0]))
        #expect(controller.content.presentation.primary?.id != "audio.volume")
        #expect(controller.content.presentation.primary?.id != "display.brightness")
        #expect(rig.companion.entrances == 1)
        // "In the Island": the Island's readout, no pill.
        h.settings.set(.levelsPlacement, .island)
        h.hub.publish("audio.output.volume", .number(50))
        #expect(controller.content.presentation.primary?.id == "audio.volume")
        #expect(rig.companion.entrances == 1)
        controller.stop()
    }
}

@MainActor @Suite struct IslandBrightnessEstimateTests {
    @Test func anEstimateShowsThePercentAndApproximateNitsNeverPlainNits() {
        let scheduler = ManualScheduler()
        let hub = FakeSensorHub(catalog: islandDescriptors())
        let log = ActivityLog(scheduler: scheduler)
        let sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                             appName: { $0 }, scheduler: scheduler))
        hub.publish("display.brightnessEvents", .vector([190, 65, 0]))
        sources.update(enabled: [.brightness], needsFocusState: false)
        hub.publish("display.brightnessEvents", .vector([240, 77.5, 1]))
        let posted = log.posts("display.brightness").last
        #expect(posted?.subtitle == "78%")
        #expect(posted?.rows.first?.value == "≈ 240 nits")
        hub.publish("display.brightnessEvents", .vector([260, 80, 0]))
        #expect(log.posts("display.brightness").last?.subtitle == "260 nits")
    }

    @Test func besideThePopUpTheIslandPostsNoLevelReadouts() {
        let scheduler = ManualScheduler()
        let hub = FakeSensorHub(catalog: islandDescriptors())
        let log = ActivityLog(scheduler: scheduler)
        let sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                             appName: { $0 }, scheduler: scheduler,
                                                             levelsBesideHUD: { true }))
        hub.publish("display.brightnessEvents", .vector([190, 65, 0]))
        hub.publish("audio.output.volume", .number(40))
        sources.update(enabled: [.brightness, .audio], needsFocusState: false)
        hub.publish("display.brightnessEvents", .vector([240, 77.5, 0]))
        hub.publish("audio.output.volume", .number(50))
        #expect(log.posts("display.brightness").isEmpty)
        #expect(log.posts("audio.volume").isEmpty)
    }
}
