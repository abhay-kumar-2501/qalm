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
        #expect(Set(ids) == [DisplayBrightnessWatchProbe.id, AudioProbe.id, CameraProbe.id])
        #expect(ProbeRegistry.factories(for: .full).map(\.id) == ProbeRegistry.all.map(\.id))
        // Every island metric belongs to one of the two probes.
        let covered = Set(ProbeRegistry.factories(for: .island).flatMap(\.metricIDs))
        #expect(covered.isSuperset(of: islandMetrics))
        #expect(ids.count == 3)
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
        // the same factory on a full hub runs the ambient timer.
        let factory = standIn(["audio.output.volume", "display.brightnessEvents", "cpu.load.total"])
        #expect(HubFixture(backgroundHistory: true).hub([factory]).load.timedTiers == [.ambient])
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
        #expect(hub.load.timedTiers == [.ambient])
    }

    @Test func theIslandProfileHasNoTrackpadForce() {
        let f = HubFixture()
        let hub = islandHub(f, [])
        #expect(hub.force is NoTrackpadForce)
    }
}
