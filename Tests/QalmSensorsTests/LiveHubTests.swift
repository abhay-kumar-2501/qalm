import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// The real hub on this Mac: every real probe, the real serial queue and dispatch timers, the
/// quarantine in a temp directory (never the app's folder). Skipped on CI.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
struct LiveHubTests {
    func makeHub(_ settings: MemorySettings, _ directory: URL) -> LiveSensorHub {
        let queue = DispatchQueue(label: "dev.qalm.sensors.test")
        return LiveSensorHub(power: FakePower(), settings: settings, log: Log(), factories: ProbeRegistry.all,
                             executor: SerialQueueExecutor(queue: queue), timers: DispatchTimerScheduler(queue: queue),
                             quarantine: { Quarantine(directory: directory) }, force: NoTrackpadForce())
    }

    func waitFor(_ seconds: Double, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func discoversSubscribesAndStops() async throws {
        let settings = MemorySettings()
        settings.set(SettingKey<Bool>.telemetryKeepHistory, false)
        let directory = temporaryDirectory()
        let hub = makeHub(settings, directory)
        await waitFor(10) { hub.isDiscovered }
        #expect(hub.catalog.count > 150)
        #expect(hub.load.timers == 0)

        var got: [MetricReading] = []
        let ids: Set<MetricID> = ["cpu.load.total", "memory.used", "thermal.soc.max", "battery.percent", "display.nits"]
        let token = hub.subscribe(ids, demand: .fast) { got += $0 }
        #expect(hub.load.timedTiers.contains(.fast))
        await waitFor(3) { Set(got.map(\.id)).isSuperset(of: ids.filter { hub.descriptor($0) != nil }) }
        for id in ids where hub.descriptor(id) != nil { #expect(hub.latest(id) != nil, "\(id) never arrived") }
        token.cancel()
        #expect(hub.load.timers == 0)

        // The quarantine file only says ok for the undocumented probes that ran.
        let text = try String(contentsOf: directory.appendingPathComponent(Quarantine.fileName), encoding: .utf8)
        #expect(!text.contains("inflight"))

        settings.set(SettingKey<Bool>.sensorsUndocumented, false)
        await waitFor(10) { hub.isDiscovered }
        #expect(!hub.catalog.contains { $0.source.isUndocumented })
        hub.shutDown()
    }
}
