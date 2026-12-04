import Foundation
import QalmCore
@testable import QalmIsland

/// A one-shot scheduler driven by hand: `advance(by:)` runs whatever falls due, in order.
@MainActor final class ManualScheduler: OneShotScheduling {
    private struct Job {
        let id: Int
        let due: Double
        let body: @MainActor () -> Void
    }

    private(set) var now: Double = 0
    private var jobs: [Job] = []
    private var nextID = 0

    var pending: Int { jobs.count }
    /// Delays asked for, in order (tests check 0.15, 0.4, 20 ...).
    private(set) var requested: [Double] = []

    func schedule(after seconds: Double, _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        nextID += 1
        let id = nextID
        requested.append(seconds)
        jobs.append(Job(id: id, due: now + seconds, body: body))
        return ObservationToken { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.jobs.removeAll { $0.id == id } }
            } else {
                Task { @MainActor in self?.jobs.removeAll { $0.id == id } }
            }
        }
    }

    func advance(by seconds: Double) {
        let target = now + seconds
        while let next = jobs.filter({ $0.due <= target + 1e-9 }).min(by: { $0.due < $1.due }) {
            jobs.removeAll { $0.id == next.id }
            now = max(now, next.due)
            next.body()
        }
        now = target
    }
}

/// Records what reaches the activity bus.
@MainActor final class ActivityLog {
    let center: ActivityCenter
    private(set) var events: [ActivityEvent] = []
    private var token: ObservationToken?

    init(scheduler: ManualScheduler = ManualScheduler()) {
        center = ActivityCenter(scheduler: scheduler)
        token = center.observe { [weak self] in self?.events.append($0) }
    }

    var posted: [Activity] {
        events.compactMap { if case .posted(let a) = $0 { a } else { nil } }
    }

    var ended: [String] {
        events.compactMap { if case .ended(let id) = $0 { id } else { nil } }
    }

    func posts(_ id: String) -> [Activity] { posted.filter { $0.id == id } }

    func clear() { events.removeAll() }
}

/// Descriptors for the metrics the Island's sources and glyphs read.
func islandDescriptors(including extra: [MetricDescriptor] = []) -> [MetricDescriptor] {
    func d(_ id: String, _ unit: MetricUnit = .none, range: ClosedRange<Double>? = nil) -> MetricDescriptor {
        FakeSensorHub.descriptor(MetricID(id), unit: unit, range: range)
    }
    return [
        d("power.source"), d("battery.isCharging"), d("battery.percent", .percent, range: 0...100),
        d("power.adapter.watts", .watts), d("power.adapter.name"), d("battery.timeRemaining", .seconds),
        d("power.systemLoad", .watts, range: 0...100),
        d("audio.output.volume", .percent, range: 0...100), d("audio.output.muted"), d("audio.output.device"),
        d("audio.output.transport"), d("audio.output.volumeDB", .decibels),
        d("audio.input.inUse"), d("audio.input.muted"), d("display.brightnessEvents", .nits), d("camera.inUse"), d("audio.clients"), d("audio.processes"),
        d("bluetooth.connectEvents"), d("bluetooth.device.battery"),
        d("cpu.load.perCore", .percent, range: 0...100), d("cpu.load.total", .percent, range: 0...100),
        d("thermal.soc.max", .celsius, range: 0...120), d("network.down", .bitsPerSecond),
    ] + extra
}
