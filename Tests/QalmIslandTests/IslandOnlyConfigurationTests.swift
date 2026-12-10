import AppKit
import Foundation
import QalmCore
import SwiftUI
import Testing
@testable import QalmIsland

/// `IslandFeature.Configuration`: the full app is unchanged, the Island-only app has no menu bar
/// readout, no pill under the system pop-up, and only music and calendar under Activities.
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

    @Test func theSettingsKindsAreOnlyMusicAndCalendar() {
        let only = IslandSettingsModel(context: h.context, activityKinds: IslandFeature.Configuration.islandOnly.activityKinds)
        #expect(only.activityKinds == [.nowPlaying, .calendar])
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

    /// Everything the audio, brightness, privacy and media sources subscribe to is in the Island-only
    /// sensor profile's list (`IslandSensorNeeds`, which QalmSensors turns into `islandMetrics`): taken
    /// from the sources' own subscriptions, so a new metric a source reads fails here.
    @Test func everyMetricTheIslandSourcesReadIsInTheSensorProfile() {
        let env = IslandSystemSources.Environment(hub: h.hub, activities: h.activities, verbs: VerbRegistry(),
                                                  appName: { $0 }, scheduler: h.scheduler)
        let sources = IslandSystemSources(environment: env)
        sources.update(enabled: [.audio, .brightness, .privacy, .nowPlaying], needsFocusState: false)
        let subscribed = Set(h.hub.activeSubscriptions.flatMap(\.ids))
        #expect(subscribed.contains("camera.inUse") && subscribed.contains("audio.output.sampleRate"))
        #expect(subscribed.isSubset(of: Set(IslandSensorNeeds.metrics)),
                "\(subscribed.subtracting(IslandSensorNeeds.metrics))")
        sources.stop()
    }
}
