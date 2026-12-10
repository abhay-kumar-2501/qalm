import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// A probe that declares island metrics, standing in for the audio and brightness probes.
final class IslandStandInProbe: ScriptedProbe, @unchecked Sendable {
    override class var id: String { "test.islandStandIn" }
    override class var metricIDs: [MetricID] { ["audio.output.volume", "display.brightnessEvents", "cpu.load.total"] }
}

private func standIn(_ ids: [MetricID]) -> ProbeFactory {
    ProbeFactory(IslandStandInProbe.self) { _ in
        IslandStandInProbe(descriptors: ids.map { descriptor($0) }) { ids.map { MetricReading.number($0, 1) } }
    }
}

/// `SensorProfile.island`: the Island-only app's hub loads two probes, has no timer at idle and
/// never samples background history.
@MainActor @Suite struct IslandProfileTests {
    private func islandHub(_ f: HubFixture, _ factories: [ProbeFactory]) -> LiveSensorHub {
        let directory = f.directory
        return LiveSensorHub(power: f.power, settings: f.settings, log: Log(), factories: factories,
                             executor: InlineExecutor(), timers: f.timers,
                             quarantine: { Quarantine(directory: directory) }, clock: f.clock.closure,
                             force: nil, profile: .island)
    }

    @Test func theRegistryFilterKeepsOnlyTheAudioAndBrightnessProbes() {
        let ids = ProbeRegistry.factories(for: .island).map { $0.id }
        #expect(Set(ids) == [DisplayBrightnessWatchProbe.id, AudioProbe.id, CameraProbe.id, PowerSourcesProbe.id,
                             BatteryElectricalProbe.id, BatteryHealthProbe.id, BluetoothProbe.id,
                             BluetoothConnectProbe.id])
        #expect(ProbeRegistry.factories(for: .full).map(\.id) == ProbeRegistry.all.map(\.id))
        #expect(ids.count == 8)
    }

    /// Every metric the Island's sources read has a provider in the island profile, except `system.focus`
    /// (no probe exists yet, so the Focus activity stays off). The QalmIsland test proves the list equals
    /// the sources' subscriptions; this proves the list is served.
    @Test func everyIslandMetricHasAProviderInTheProfile() {
        let provided = Set(ProbeRegistry.factories(for: .island).flatMap(\.metricIDs))
        let missing = Set(islandMetrics).subtracting(provided)
        #expect(missing == ["system.focus"], "\(missing)")
        // And no probe is loaded for nothing: each one serves a listed metric.
        for factory in ProbeRegistry.factories(for: .island) {
            #expect(!Set(factory.metricIDs).isDisjoint(with: islandMetrics), "\(factory.id)")
        }
    }

    @Test func aHubWithTheProfileDiscoversOnlyThoseProbes() {
        let f = HubFixture()
        let audio = standIn(["audio.output.volume"])
        let cpu = ProbeFactory(EventProbe.self) { _ in EventProbe(descriptors: [descriptor("cpu.load.total")]) { [] } }
        let hub = islandHub(f, [cpu, audio])
        let ids: [MetricID] = hub.catalog.map { $0.id }
        #expect(ids == ["audio.output.volume"])
    }

    @Test func noTimerAtIdleAndHistoryStaysOffEvenWithKeepHistoryOn() {
        let f = HubFixture(backgroundHistory: true)
        // The stand-in also has a background-history metric (cpu.load.total), so the gate is exercised:
        // the same factory on a full hub runs the background-history timer.
        let factory = standIn(["audio.output.volume", "display.brightnessEvents", "cpu.load.total"])
        #expect(HubFixture(backgroundHistory: true).hub([factory]).load.timedTiers == [LiveSensorHub.backgroundHistoryDemand])
        let hub = islandHub(f, [factory])
        #expect(hub.catalog.count == 3)
        #expect(hub.load.timers == 0 && hub.load.timedTiers.isEmpty && f.timers.live.isEmpty)
        // Changing the switch while running changes nothing either.
        f.settings.set(SettingKey<Bool>.telemetryKeepHistory, false)
        f.settings.set(SettingKey<Bool>.telemetryKeepHistory, true)
        #expect(hub.load.timers == 0 && f.timers.live.isEmpty)
    }

    @Test func theFullProfileStillSamplesBackgroundHistory() {
        let f = HubFixture(backgroundHistory: true)
        let hub = f.hub([ProbeFactory(PublicProbe.self) { _ in makePublicProbe(["cpu.load.total"]) }])
        // Background history runs at the slow tier since #119 (once a minute when idle).
        #expect(LiveSensorHub.backgroundHistoryDemand == .slow)
        #expect(hub.load.timedTiers == [LiveSensorHub.backgroundHistoryDemand])
    }

    @Test func theIslandProfileHasNoTrackpadForce() {
        let f = HubFixture()
        let hub = islandHub(f, [])
        #expect(hub.force is NoTrackpadForce)
    }
}
