import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmIsland

/// `IslandFeature.Configuration`: the full app is unchanged, the Island-only app has no menu bar
/// readout, no pill under the system pop-up, and only music and timers under Activities (the
/// calendar's one switch is the host's Events switch, linked by `IslandFeature.follow`).
@MainActor @Suite struct IslandOnlyConfigurationTests {
    let h = IslandHarness()

    /// Counts what the feature builds, so "never built" can be asserted.
    @MainActor final class Built {
        var readouts = 0
        var levels = 0
    }

    func feature(_ configuration: IslandFeature.Configuration, built: Built) -> IslandFeature {
        let h = self.h
        return IslandFeature(
            context: h.context,
            dependencies: .init(island: h.islandDependencies,
                                makeReadout: { _ in built.readouts += 1; return nil },
                                makeLevels: { _ in built.levels += 1; return nil },
                                readoutHost: { .fake() }),
            configuration: configuration)
    }

    @Test func theDefaultIsFullAndFullChangesNothing() {
        #expect(IslandFeature.Configuration.full == .init(menuBarReadout: true, levelsPill: true, activityKinds: nil))
        let built = Built()
        let full = feature(.full, built: built)
        full.start()
        #expect(built.readouts == 1 && built.levels == 1)
        full.stop()
        #expect(h.makeFeature().configuration == .full)
    }

    @Test func islandOnlyBuildsNoReadoutAndNoLevelsCompanion() {
        let built = Built()
        let only = feature(.islandOnly, built: built)
        only.start()
        #expect(built.readouts == 0 && built.levels == 0)
        #expect(only.menuItems().isEmpty)
        #expect(only.diagnostics.windowsOnScreen == 1)             // the Island itself still runs
        only.stop()
        #expect(built.readouts == 0 && built.levels == 0)
    }

    @Test func islandOnlyHasASettingsViewAndKeepsTheStoredPlacement() {
        h.settings.set(.levelsPlacement, .nextToHUD)
        h.settings.set(.levelsPlacementMigrated, true)
        let built = Built()
        let only = feature(.islandOnly, built: built)
        #expect(only.makeSettingsView() != nil)
        only.start()
        #expect(h.settings.get(.levelsPlacement) == .nextToHUD)    // the stored choice is left alone
        only.stop()
    }

    @Test func theIslandStillShowsVolumeAndBrightnessWithNoReadoutOrPill() {
        h.settings.set(.levelsPlacement, .nextToHUD)
        h.settings.set(.levelsPlacementMigrated, true)
        h.system.addStatusItem(x: 1001)
        h.system.menuEdge = IslandMenuTitles(maxX: 300, cgY: 0)
        let only = feature(.islandOnly, built: Built())
        h.hub.publish("audio.output.volume", .number(40))
        h.hub.publish("display.brightnessEvents", .vector([200, 50, 0]))
        only.start()
        h.scheduler.advance(by: 1)
        h.hub.publish("audio.output.volume", .number(46.25))
        #expect(only.controller?.content.presentation.primary?.id == "audio.volume")
        h.scheduler.advance(by: 2)
        h.hub.publish("display.brightnessEvents", .vector([240, 56.25, 0]))
        #expect(only.controller?.content.presentation.primary?.id == "display.brightness")
        only.stop()
    }

    @Test func theSettingsKindsAreOnlyMusicAndTimers() {
        let only = IslandSettingsModel(context: h.context, activityKinds: IslandFeature.Configuration.islandOnly.activityKinds)
        #expect(only.activityKinds == [.nowPlaying, .timer])
        #expect(!only.activityKinds.contains(.calendar))   // Events is the one calendar switch
        // The readouts keep their own section, as today.
        #expect(IslandSettingsModel.readoutKinds == [.audio, .brightness])
        let full = IslandSettingsModel(context: h.context)
        #expect(full.activityKinds.count > 2)
        #expect(full.activityKinds.contains(.nowPlaying) && full.activityKinds.contains(.calendar))
        #expect(full.activityKinds.contains(.power) && full.activityKinds.contains(.clipboard))
    }

    @Test func theSettingsViewShowsTheRightSectionsInBothConfigurations() {
        let expected: [(IslandFeature.Configuration, IslandMenuBarSettingsView.Sections)] = [
            (.full, .init(readoutSwitch: true, readoutSection: true, levelsPill: true, menus: true)),
            (.islandOnly, .init(readoutSwitch: false, readoutSection: false, levelsPill: false, menus: true)),
        ]
        for (configuration, sections) in expected {
            let view = feature(configuration, built: Built()).settingsView()
            #expect(IslandMenuBarSettingsView.sections(islandVisible: true, readout: view.readoutSection != nil,
                                                       levelsPill: view.showsLevelsPill) == sections)
            // Island off: only the Island switch itself is left.
            #expect(IslandMenuBarSettingsView.sections(islandVisible: false, readout: view.readoutSection != nil,
                                                       levelsPill: view.showsLevelsPill).readoutSwitch == false)
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(x: 0, y: 0, width: 560, height: 700)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.height > 0)
        }
    }

    /// The Island-only sensor list, driven from `ActivityKind` itself. `IslandKinds.provider` is an
    /// exhaustive switch (no `default`), so a new kind does not compile until its provider is decided.
    /// Every `.sensorSource` kind, built alone, must be handled by an Island source that subscribes to
    /// something, all inside `IslandSensorNeeds.metrics`; with the battery glance's own subscriptions the
    /// union must EQUAL the list (both directions). `IslandProfileTests` (QalmSensors) then proves every
    /// listed metric has a probe in the island profile, so every subscription has a provider.
    ///
    /// Kinds and providers: power, audio (volume, output, microphone), brightness, privacy (microphone,
    /// camera, calls), nowPlaying (media), bluetooth, focus: sensor sources. timer, calendar: QalmTime.
    /// notice: Core. claude, autopilot, automation, clipboard, windowSnap, capture, keepAwake, network:
    /// other feature modules. Lock, sleep and display changes are system observers, not hub metrics.
    @Test func theSensorListIsExactlyWhatTheIslandKindsSubscribeTo() {
        var union: Set<MetricID> = []
        for kind in ActivityKind.allCases {
            switch IslandKinds.provider(kind) {
            case .sensorSource:
                let hub = FakeSensorHub(catalog: islandDescriptors(including: [FakeSensorHub.descriptor("system.focus")]))
                let env = IslandSystemSources.Environment(hub: hub, activities: h.activities, verbs: VerbRegistry(),
                                                          appName: { $0 }, scheduler: h.scheduler)
                let sources = IslandSystemSources(environment: env)
                sources.update(enabled: [kind], needsFocusState: false)
                #expect(sources.installedKinds == [kind], "no Island source handles \(kind)")
                let ids = Set(hub.activeSubscriptions.flatMap(\.ids))
                #expect(!ids.isEmpty, "\(kind) subscribes to nothing")
                #expect(ids.isSubset(of: Set(IslandSensorNeeds.metrics)), "\(kind): \(ids.subtracting(IslandSensorNeeds.metrics))")
                union.formUnion(ids)
                sources.stop()
            case .qalmTime, .core, .otherFeature:
                break   // posts through another module; no hub metric of the Island's own
            }
        }
        // The battery glance (always on, `.event`/`.passive`) and the open card's live and slow reads.
        let glance: Set<MetricID> = [IslandController.powerSource, IslandController.batteryCharging,
                                     IslandController.batteryPercent, IslandController.timeRemaining,
                                     IslandController.adapterWatts, IslandController.systemLoad,
                                     IslandController.cycles, IslandController.health]
        #expect(glance.isSubset(of: Set(IslandSensorNeeds.metrics)))
        union.formUnion(glance)
        #expect(union == Set(IslandSensorNeeds.metrics),
                "list only: \(Set(IslandSensorNeeds.metrics).subtracting(union)), subscribed only: \(union.subtracting(IslandSensorNeeds.metrics))")
    }

    /// Calendar has one switch in the Island-only app: Events (`time.calendarActivity`, QalmTime's
    /// `calendarActivityKey`). Turning it on also turns the Island's calendar kind on, even one the
    /// full app had stored off; turning it off leaves the kind alone.
    @Test func theEventsSwitchIsTheOneCalendarControl() {
        let events = SettingKey<Bool>("time.calendarActivity", default: false)   // QalmTime's key, by name
        h.settings.set(.islandKindEnabled(.calendar), false)                     // off from the full app
        let model = IslandSettingsModel(context: h.context, activityKinds: IslandFeature.Configuration.islandOnly.activityKinds)
        #expect(!model.activityKinds.contains(.calendar))
        let link = IslandFeature.follow(events, enabling: .calendar, in: h.settings)
        #expect(h.settings.get(.islandKindEnabled(.calendar)) == false)   // Events still off: nothing changes

        let only = feature(.islandOnly, built: Built())
        only.start()
        let meeting = islandActivity("calendar.next", .calendar, .ongoing)
        h.activities.post(meeting)
        #expect(only.controller?.content.presentation.primary?.id != "calendar.next")   // kind off: not shown

        h.settings.set(events, true)                                   // the user turns Events on
        #expect(h.settings.get(.islandKindEnabled(.calendar)) == true)
        h.activities.post(meeting)
        #expect(only.controller?.content.presentation.primary?.id == "calendar.next")

        h.settings.set(events, false)                                  // off again: the kind is left on
        #expect(h.settings.get(.islandKindEnabled(.calendar)) == true)
        only.stop()
        link.cancel()

        // Already on at launch: the link turns the kind on at once.
        h.settings.set(.islandKindEnabled(.calendar), false)
        h.settings.set(events, true)
        let again = IslandFeature.follow(events, enabling: .calendar, in: h.settings)
        #expect(h.settings.get(.islandKindEnabled(.calendar)) == true)
        again.cancel()
    }

    /// A running timer or Pomodoro must stay visible and stoppable: the timers switch is listed even
    /// when the full app stored it off, and the user can turn it back on.
    @Test func theTimersSwitchIsListedEvenWhenStoredOff() {
        h.settings.set(.islandKindEnabled(.timer), false)
        let model = IslandSettingsModel(context: h.context, activityKinds: IslandFeature.Configuration.islandOnly.activityKinds)
        #expect(model.activityKinds.contains(.timer))
        #expect(model.isEnabled(.timer) == false)
        model.setEnabled(.timer, true)
        #expect(h.settings.get(.islandKindEnabled(.timer)) == true)
    }

    /// A metric pinned from Telemetry in the full app (`island.rightGlyph = .metric`) that is not one of
    /// the Island's own: the Island-only app draws the default glyph and lists no pin, and the stored
    /// value is left as it is, so the full app still shows the pin when it comes back.
    @Test func aPinOutsideTheIslandMetricsFallsBackAndIsKept() throws {
        let foreign: MetricID = "thermal.soc.max"
        let own: MetricID = "battery.percent"
        let allowed = try #require(IslandFeature.Configuration.islandOnly.pinnableMetrics)
        #expect(!allowed.contains(foreign) && allowed.contains(own))
        #expect(IslandFeature.Configuration.full.pinnableMetrics == nil)
        #expect(h.hub.descriptor(foreign) != nil && h.hub.descriptor(own) != nil)
        h.hub.publish(foreign, .number(41.23))
        h.hub.publish(own, .number(80))
        h.settings.set(.islandRightGlyph, .metric(foreign))

        // The rule itself: only a pin outside the list changes, to the setting's default.
        let defaultGlyph = SettingKey<IslandIdleGlyph>.islandRightGlyph.defaultValue
        #expect(IslandPinning.effective(.metric(foreign), allowed: Set(allowed)) == defaultGlyph)
        #expect(IslandPinning.effective(.metric(own), allowed: Set(allowed)) == IslandIdleGlyph.metric(own))
        #expect(IslandPinning.effective(.battery, allowed: Set(allowed)) == IslandIdleGlyph.battery)
        #expect(IslandPinning.effective(.metric(foreign), allowed: nil) == IslandIdleGlyph.metric(foreign))

        // The Island: nothing pinned is drawn or subscribed; the stored pin is untouched.
        let only = feature(.islandOnly, built: Built())
        only.start()
        #expect(only.controller?.content.pinnedMetric == nil)
        #expect(h.hub.activeDemand(for: foreign) == nil)
        #expect(h.settings.get(.islandRightGlyph) == IslandIdleGlyph.metric(foreign))

        // Settings: no pinned row for it, so no Unpin that would rewrite it.
        let model = IslandSettingsModel(context: h.context, pinnableMetrics: only.settingsView().pinnableMetrics)
        #expect(model.pinnedMetric == nil)

        // One of the Island's own metrics pinned: shown in both places.
        h.settings.set(.islandRightGlyph, .metric(own))
        #expect(model.pinnedMetric == own)
        #expect(only.controller?.content.pinnedMetric?.text.contains("80") == true)
        only.stop()

        // The full app still shows the foreign pin.
        h.settings.set(.islandRightGlyph, .metric(foreign))
        let full = feature(.full, built: Built())
        full.start()
        #expect(full.controller?.content.pinnedMetric?.text.contains("41") == true)
        #expect(full.settingsView().pinnableMetrics == nil)
        #expect(IslandSettingsModel(context: h.context).pinnedMetric == foreign)
        full.stop()
    }

    /// The controller's own subscriptions at defaults (every kind on) stay inside the list.
    @Test func theControllerSubscribesOnlyToListedMetrics() {
        let controller = h.makeController()
        controller.start()
        let ids = Set(h.hub.activeSubscriptions.flatMap(\.ids))
        #expect(!ids.isEmpty)
        #expect(ids.isSubset(of: Set(IslandSensorNeeds.metrics)), "\(ids.subtracting(IslandSensorNeeds.metrics))")
        controller.stop()
    }
}
