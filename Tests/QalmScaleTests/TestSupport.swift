import Foundation
import QalmCore
@testable import QalmScale

// MARK: Recorded frame files

/// One line of a frame file: `t,raw,contacts`. Lines starting with `#` are comments.
struct FrameRow {
    var time: Double
    var raw: Double
    var contacts: Int
    var sample: ScaleSample { ScaleSample(time: time, raw: raw, contacts: contacts) }
}

enum Frames {
    /// `Tests/ScaleFrames`, outside the test target so SwiftPM does not warn about unhandled files.
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("ScaleFrames")

    static func load(_ name: String) throws -> [FrameRow] {
        let text = try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
        return text.split(separator: "\n").compactMap { line in
            guard !line.hasPrefix("#") else { return nil }
            let parts = line.split(separator: ",")
            guard parts.count == 3, let t = Double(parts[0]), let raw = Double(parts[1]), let c = Int(parts[2]) else { return nil }
            return FrameRow(time: t, raw: raw, contacts: c)
        }
    }

    static func replay(_ name: String, config: ScaleConfig = ScaleConfig()) throws -> [ScaleReading] {
        var processor = ScaleProcessor(config: config)
        return try load(name).map { processor.ingest($0.sample) }
    }
}

extension Array where Element == ScaleReading {
    /// The phases in order, consecutive repeats collapsed.
    var phaseSequence: [ScalePhase] {
        var out: [ScalePhase] = []
        for reading in self where out.last != reading.phase { out.append(reading.phase) }
        return out
    }
}

/// A synthetic trace built in code: a finger at `finger`, then `step` more after `at` seconds.
func syntheticTrace(finger: Double, step: Double, stepAt: Double = 3, duration: Double = 8, hz: Double = 100,
                    noise: Double = 0.2, seed: UInt64 = 7) -> [ScaleSample] {
    var generator = SplitMix(seed: seed)
    var samples: [ScaleSample] = []
    let count = Int(duration * hz)
    for i in 0..<count {
        let t = Double(i) / hz
        var level = finger
        if t > stepAt { level += step * min(1, (t - stepAt) / 0.15) }
        samples.append(ScaleSample(time: t, raw: max(0, level + generator.gaussian() * noise), contacts: 1))
    }
    return samples
}

/// Deterministic noise, so the tests never flake.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func gaussian() -> Double {
        let u1 = max(uniform(), 1e-12), u2 = uniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}

// MARK: Fakes

@MainActor final class FakeSettings: SettingsStoring {
    var values: [String: Any] = [:]
    func get<V>(_ key: SettingKey<V>) -> V { values[key.name] as? V ?? key.defaultValue }
    func set<V>(_ key: SettingKey<V>, _ value: V) { values[key.name] = value }
    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken { ObservationToken {} }
}

/// A scheduler on virtual time: nothing fires until the test advances the clock.
@MainActor final class ManualClock: OneShotScheduling {
    private struct Pending { var id: Int; var due: TimeInterval; var body: @MainActor () -> Void }
    private(set) var now: TimeInterval = 1000
    private var pending: [Pending] = []
    private var nextID = 0

    var pendingCount: Int { pending.count }

    func schedule(after seconds: Double, _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        nextID += 1
        let id = nextID
        pending.append(Pending(id: id, due: now + seconds, body: body))
        return ObservationToken { [self] in
            MainActor.assumeIsolated { pending.removeAll { $0.id == id } }
        }
    }

    func advance(by seconds: TimeInterval) {
        let target = now + seconds
        while let next = pending.filter({ $0.due <= target }).min(by: { $0.due < $1.due }) {
            now = max(now, next.due)
            pending.removeAll { $0.id == next.id }
            next.body()
        }
        now = target
    }
}

@MainActor struct SessionRig {
    let force: FakeTrackpadForce
    let settings = FakeSettings()
    let clock = ManualClock()
    let session: ScaleSession
    let haptics: HapticCounter

    init(available: Bool = true, osBuild: String = "25F84") {
        force = FakeTrackpadForce(isAvailable: available)
        haptics = HapticCounter()
        let clock = self.clock
        let counter = haptics
        session = ScaleSession(force: force, settings: settings, scheduler: clock,
                               uptime: { clock.now }, haptic: { counter.count += 1 }, now: { Date(timeIntervalSince1970: 0) },
                               osBuild: osBuild)
    }

    /// Feeds a trace at its own timestamps, advancing the virtual clock with it.
    func feed(_ samples: [ScaleSample], grams: Bool = true) {
        var last = samples.first?.time ?? 0
        for sample in samples {
            clock.advance(by: max(0, sample.time - last))
            last = sample.time
            force.emit(ForceFrame(grams: grams ? sample.raw : nil, normalized: min(1, sample.raw / 100),
                                  contacts: sample.contacts, timestamp: sample.time))
        }
    }
}

@MainActor final class HapticCounter { var count = 0 }
