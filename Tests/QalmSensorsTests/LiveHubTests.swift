import Foundation
import QalmCore
import Testing
@testable import QalmSensors

/// The real hub on this Mac: every real probe, the real serial queue and dispatch timers, the
/// quarantine in a temp directory (never the app's folder). Skipped on CI.
@MainActor @Suite(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil, "runs every real probe on this Mac, outside CI"))
struct LiveHubTests {
    func makeHub(_ settings: MemorySettings, _ directory: URL) -> LiveSensorHub {
        let queue = DispatchQueue(label: "dev.qalm.sensors.test")
        return LiveSensorHub(power: FakePower(), settings: settings, log: Log(), factories: ProbeRegistry.all,
                             executor: SerialQueueExecutor(queue: queue), timers: DispatchTimerScheduler(queue: queue),
                             quarantine: { Quarantine(directory: directory) }, force: NoTrackpadForce())
    }

    /// Waits until `done()` holds, re-checking whenever the hub reports a change through
    /// `changes` (catalog changes and delivered readings). There is no wall-clock budget for the
    /// real probes, which take many seconds on a loaded Mac: `limit` only bounds a wait for
    /// something that never comes, and running out is recorded instead of falling through.
    func wait(_ what: String, _ changes: inout AsyncStream<Void>.Iterator, _ poke: AsyncStream<Void>.Continuation,
              limit: Duration = .seconds(90), _ done: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        let deadline = ContinuousClock.now.advanced(by: limit)
        let timer = Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            poke.yield()
        }
        defer { timer.cancel() }
        while !done() {
            if ContinuousClock.now >= deadline {
                Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation)
                return
            }
            _ = await changes.next(isolation: #isolation)
        }
    }

    @Test func discoversSubscribesAndStops() async throws {
        let settings = MemorySettings()
        settings.set(SettingKey<Bool>.telemetryKeepHistory, false)
        let directory = temporaryDirectory()
        let hub = makeHub(settings, directory)
        let (stream, poke) = AsyncStream<Void>.makeStream()
        var changes = stream.makeAsyncIterator()
        let catalogToken = hub.observeCatalog { poke.yield() }
        await wait("discovery", &changes, poke) { hub.isDiscovered }
        #expect(hub.catalog.count > 150)
        #expect(hub.load.timers == 0)

        var got: [MetricReading] = []
        let ids: Set<MetricID> = ["cpu.load.total", "memory.used", "thermal.soc.max", "battery.percent", "display.nits"]
        let token = hub.subscribe(ids, demand: .fast) { got += $0; poke.yield() }
        #expect(hub.load.timedTiers.contains(.fast))
        await wait("readings", &changes, poke) { Set(got.map(\.id)).isSuperset(of: ids.filter { hub.descriptor($0) != nil }) }
        for id in ids where hub.descriptor(id) != nil { #expect(hub.latest(id) != nil, "\(id) never arrived") }
        token.cancel()
        #expect(hub.load.timers == 0)

        // The quarantine file only says ok for the undocumented probes that ran.
        let text = try String(contentsOf: directory.appendingPathComponent(Quarantine.fileName), encoding: .utf8)
        #expect(!text.contains("inflight"))

        settings.set(SettingKey<Bool>.sensorsUndocumented, false)
        await wait("rediscovery", &changes, poke) { hub.isDiscovered }
        #expect(!hub.catalog.contains { $0.source.isUndocumented })
        catalogToken.cancel()
        hub.shutDown()
    }
}
