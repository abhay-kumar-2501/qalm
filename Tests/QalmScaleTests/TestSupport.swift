import AppKit
import Foundation
import QalmCore
import SwiftUI
@testable import QalmScale

// MARK: Traces

/// One frame as the force path delivers it: summed pressure (integer grams) and contact count.
struct Frame {
    var time: Double
    var raw: Double
    var contacts: Int
    /// The contacts' driver ids, when a test cares which finger is which.
    var ids: [Int] = []
}

/// A resting finger at `finger` raw with integer jitter of ±`jitter`, sampled at 125 Hz like the
/// real trackpad. `item` grams arrive at `itemAt` over 0.15 s and leave at `itemOff` (if set).
func trace(finger: Double = 40, jitter: Int = 2, item: Double = 0, itemAt: Double = 2, itemOff: Double? = nil,
           from start: Double = 0, duration: Double = 5, hz: Double = 125, seed: UInt64 = 7) -> [Frame] {
    var generator = SplitMix(seed: seed)
    return (0..<Int(duration * hz)).map { i in
        let t = start + Double(i) / hz
        let local = t - start
        var load = 0.0
        if local > itemAt { load = item * min(1, (local - itemAt) / 0.15) }
        if let itemOff, local > itemOff { load = item * max(0, 1 - (local - itemOff) / 0.15) }
        let noise = jitter > 0 ? Double(generator.int(in: -jitter...jitter)) : 0
        return Frame(time: t, raw: max(0, (finger + load).rounded() + noise), contacts: 1)
    }
}

extension ScaleEngine {
    mutating func feed(_ frames: [Frame]) {
        for frame in frames { ingest(raw: frame.raw, contacts: frame.contacts, time: frame.time, ids: frame.ids) }
    }
}

/// A piecewise-linear value over time: `(time, value)` knots, held before the first and after the last.
func ramp(_ knots: [(Double, Double)]) -> @Sendable (Double) -> Double {
    let knots = knots
    return { t in
        guard let first = knots.first, let last = knots.last else { return 0 }
        if t <= first.0 { return first.1 }
        if t >= last.0 { return last.1 }
        for (a, b) in zip(knots, knots.dropFirst()) where t <= b.0 {
            return a.1 + (b.1 - a.1) * (t - a.0) / (b.0 - a.0)
        }
        return last.1
    }
}

/// A load that arrives or leaves over 0.15 s: `steps` are `(time, grams)` from then on.
func steps(_ steps: [(Double, Double)]) -> @Sendable (Double) -> Double {
    var knots: [(Double, Double)] = [(0, 0)]
    for (time, grams) in steps {
        knots.append((time, knots.last!.1))
        knots.append((time + 0.15, grams))
    }
    return ramp(knots)
}

/// A scenario at 125 Hz: the finger's own pressure, a load on the pad that the `sensor` curve turns
/// into raw units, an optional extra contact's pressure, ±`jitter` integer noise and a 9 Hz tremor.
func synth(from start: Double = 0, duration: Double, seed: UInt64 = 7, jitter: Int = 2, tremor: Double = 0,
           finger: @Sendable (Double) -> Double = { _ in 40 }, load: @Sendable (Double) -> Double = { _ in 0 },
           sensor: @Sendable (Double) -> Double = { $0 }, contacts: @Sendable (Double) -> Int = { _ in 1 },
           extra: @Sendable (Double) -> Double = { _ in 0 }, ids: @Sendable (Double) -> [Int] = { _ in [] },
           hz: Double = 125) -> [Frame] {
    var generator = SplitMix(seed: seed)
    return (0..<Int(duration * hz)).map { i in
        let t = start + Double(i) / hz
        let noise = jitter > 0 ? Double(generator.int(in: -jitter...jitter)) : 0
        let raw = finger(t) + sensor(load(t)) + extra(t) + tremor * sin(2 * .pi * 9 * t)
        return Frame(time: t, raw: max(0, raw.rounded() + noise), contacts: contacts(t), ids: ids(t))
    }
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
    mutating func int(in range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }
}

// MARK: Fakes

@MainActor final class FakeSettings: SettingsStoring {
    var values: [String: Any] = [:]
    private var observers: [String: [Int: () -> Void]] = [:]
    private var nextObserver = 0

    func get<V>(_ key: SettingKey<V>) -> V { values[key.name] as? V ?? key.defaultValue }
    func set<V>(_ key: SettingKey<V>, _ value: V) {
        values[key.name] = value
        observers[key.name]?.values.forEach { $0() }
    }
    func observe<V>(_ key: SettingKey<V>, _ onChange: @escaping @MainActor (V) -> Void) -> ObservationToken {
        nextObserver += 1
        let id = nextObserver
        observers[key.name, default: [:]][id] = { [unowned self] in onChange(self.get(key)) }
        return ObservationToken { [weak self] in
            MainActor.assumeIsolated { _ = self?.observers[key.name]?.removeValue(forKey: id) }
        }
    }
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

@MainActor final class HapticCounter { var count = 0 }
@MainActor final class Announcements { var texts: [String] = [] }

@MainActor struct SessionRig {
    static let model = "Mac16,12"
    static let familyID = 110

    let force: FakeTrackpadForce
    let settings: FakeSettings
    let clock = ManualClock()
    let session: ScaleSession
    let haptics = HapticCounter()
    let announcements = Announcements()

    init(available: Bool = true, settings: FakeSettings = FakeSettings(), model: String = SessionRig.model,
         prepare: (FakeSettings) -> Void = { _ in }) {
        force = FakeTrackpadForce(isAvailable: available, deviceFamilyID: Self.familyID)
        self.settings = settings
        prepare(settings)
        let clock = self.clock
        let counter = haptics
        let spoken = announcements
        session = ScaleSession(force: force, settings: settings, scheduler: clock, uptime: { clock.now },
                               haptic: { counter.count += 1 }, announce: { spoken.texts.append($0) }, now: { Date(timeIntervalSince1970: 1_800_000_000) },
                               model: model)
    }

    /// Emits frames at their own timestamps, advancing the virtual clock with them.
    func feed(_ frames: [Frame], grams: Bool = true) {
        var last = frames.first?.time ?? 0
        for frame in frames {
            clock.advance(by: max(0, frame.time - last))
            last = frame.time
            let touches = frame.ids.map { ForceContact(id: $0, x: 0.5, y: 0.5, pressure: frame.raw / Double(max(1, frame.ids.count))) }
            force.emit(ForceFrame(grams: grams ? frame.raw : nil, normalized: min(1, frame.raw / 500),
                                  contacts: frame.contacts, timestamp: frame.time, touches: touches))
        }
    }

    /// A frame with no contact: the finger lifted.
    func lift(at time: Double) {
        force.emit(ForceFrame(grams: 0, normalized: 0, contacts: 0, timestamp: time))
    }
}

// MARK: Offscreen rendering

/// Draws a SwiftUI view through an `NSHostingView` in a borderless offscreen window, on the
/// window background colour the glass would sit over.
@MainActor enum ScaleRender {
    static func bitmap<V: View>(_ view: V, size: CGSize, dark: Bool = false) -> NSBitmapImageRep? {
        let root = view
            .environment(\.colorScheme, dark ? .dark : .light)
            .frame(width: size.width, height: size.height)
            .background(dark ? Color(white: 0.16) : Color(white: 0.94))
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        window.contentView = nil
        return rep
    }

    /// Distinct colours on a sparse grid: a blank or failed render has very few.
    static func distinctColours(_ rep: NSBitmapImageRep) -> Int {
        var seen = Set<UInt32>()
        for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 4) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                seen.insert(UInt32(c.redComponent * 255) << 16 | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
            }
        }
        return seen.count
    }
}
