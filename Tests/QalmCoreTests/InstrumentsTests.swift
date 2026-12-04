import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct InstrumentsTests {
    private func store() -> SettingsStore {
        SettingsStore(fileURL: makeTempDirectory().appendingPathComponent("settings.json"))
    }

    @Test func hidingSwitchesEveryInstrumentOffAndLeavesTheIslandAlone() {
        let settings = store()
        #expect(Instruments.isShown(settings))
        Instruments.setShown(false, settings: settings)
        #expect(!Instruments.isShown(settings))
        for id in [FeatureID.telemetry, .sensors, .scale] { #expect(settings.get(.featureEnabled(id)) == false, "\(id)") }
        #expect(settings.get(.islandReadoutEnabled) == false)
        #expect(settings.get(.featureEnabled(.island)) == true)
        #expect(settings.get(.featureEnabled(.launcher)) == true)
    }

    @Test func restoringBringsBackExactlyTheEarlierState() {
        let settings = store()
        settings.set(.featureEnabled(.telemetry), false)     // the user had Mac Stats off already
        settings.set(.islandReadoutEnabled, false)           // and the readout off
        Instruments.setShown(false, settings: settings)
        Instruments.setShown(true, settings: settings)
        #expect(Instruments.isShown(settings))
        #expect(settings.get(.featureEnabled(.telemetry)) == false)
        #expect(settings.get(.featureEnabled(.sensors)) == true)
        #expect(settings.get(.featureEnabled(.scale)) == true)
        #expect(settings.get(.islandReadoutEnabled) == false)
        #expect(settings.get(Instruments.savedKey).isEmpty)
    }

    @Test func hidingTwiceDoesNotOverwriteTheSavedState() {
        let settings = store()
        Instruments.setShown(false, settings: settings)
        Instruments.setShown(false, settings: settings)
        Instruments.setShown(true, settings: settings)
        Instruments.setShown(true, settings: settings)       // already shown: nothing happens
        for id in [FeatureID.telemetry, .sensors, .scale] { #expect(settings.get(.featureEnabled(id)) == true, "\(id)") }
        #expect(settings.get(.islandReadoutEnabled) == true)
    }

    @Test func theRoundTripSurvivesARestart() {
        let url = makeTempDirectory().appendingPathComponent("settings.json")
        let first = SettingsStore(fileURL: url)
        first.set(.featureEnabled(.scale), false)
        Instruments.setShown(false, settings: first)
        first.flush()
        let second = SettingsStore(fileURL: url)
        #expect(!Instruments.isShown(second))
        Instruments.setShown(true, settings: second)
        #expect(second.get(.featureEnabled(.scale)) == false)
        #expect(second.get(.featureEnabled(.telemetry)) == true)
    }

    @Test func theCommandBarRowTogglesAndFollowsTheState() async {
        let settings = store()
        let provider = InstrumentsCommandProvider(settings: settings)
        #expect(provider.item(for: "") == nil)
        #expect(provider.item(for: "instruments")?.title == "Hide instruments")
        #expect(provider.item(for: "zzzzqq") == nil)
        Instruments.setShown(false, settings: settings)
        #expect(provider.item(for: "show inst")?.title == "Show instruments")
        #expect(Instruments.actionTitle(settings: settings) == "Show instruments")
    }

    @Test func aSwitchTurnedOnByHandWhileHiddenClearsTheHiddenState() {
        let settings = store()
        let tokens = Instruments.watch(settings)
        defer { tokens.forEach { $0.cancel() } }
        Instruments.setShown(false, settings: settings)
        #expect(!Instruments.isShown(settings))          // hiding itself does not trip the watcher
        settings.set(.islandReadoutEnabled, true)        // the readout, by hand
        #expect(Instruments.isShown(settings))
        #expect(settings.get(Instruments.savedKey).isEmpty)
        #expect(settings.get(.featureEnabled(.telemetry)) == false)   // the others stay as they are now
        Instruments.setShown(false, settings: settings)  // a fresh hide saves a fresh state
        Instruments.setShown(true, settings: settings)
        #expect(settings.get(.islandReadoutEnabled) == true && settings.get(.featureEnabled(.telemetry)) == false)
    }
}
