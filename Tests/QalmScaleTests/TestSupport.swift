import AppKit
import Foundation
import QalmCore
import SwiftUI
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

    init(available: Bool = true, osBuild: String = "25F84", surface: TrackpadSurface? = nil,
         date: Date = Date(timeIntervalSince1970: 0), prepare: (FakeSettings) -> Void = { _ in }) {
        force = FakeTrackpadForce(isAvailable: available, surface: surface)
        haptics = HapticCounter()
        prepare(settings)
        let clock = self.clock
        let counter = haptics
        session = ScaleSession(force: force, settings: settings, scheduler: clock,
                               uptime: { clock.now }, haptic: { counter.count += 1 }, now: { date },
                               osBuild: osBuild)
    }

    /// Feeds a trace as contact frames with touches: a finger resting near the bottom-left corner
    /// carries `finger` grams of the raw force and, once the object arrives, a second contact in
    /// the middle carries the rest.
    func feedTouches(_ samples: [ScaleSample], finger: Double = 35,
                     fingerAt: (Double, Double) = (0.12, 0.16), objectAt: (Double, Double) = (0.56, 0.5)) {
        var last = samples.first?.time ?? 0
        for sample in samples {
            clock.advance(by: max(0, sample.time - last))
            last = sample.time
            guard sample.contacts > 0 else {
                force.emit(ForceFrame(grams: 0, normalized: 0, contacts: 0, timestamp: sample.time))
                continue
            }
            let objectForce = max(0, sample.raw - finger)
            var touches = [ForceContact(id: 2, x: fingerAt.0, y: fingerAt.1, pressure: sample.raw - objectForce,
                                        majorAxis: 8.3, minorAxis: 7.2, angle: 1.3)]
            if objectForce > 0.8 {
                touches.append(ForceContact(id: 5, x: objectAt.0, y: objectAt.1, pressure: objectForce,
                                            majorAxis: 16, minorAxis: 13, angle: 0.4))
            }
            force.emit(touches: touches, timestamp: sample.time)
        }
    }
}

/// The target Mac's built-in trackpad.
let targetSurface = TrackpadSurface(isBuiltIn: true, widthMillimeters: 121.9, heightMillimeters: 74.1)

/// A calibration with gain 1, as if made with a nickel and two nickels.
func fixtureCalibration(osBuild: String = "25F84") -> ScaleCalibration {
    ScaleCalibration(engine: .contactForce, deviceFamilyID: 110, surface: targetSurface.label, gain: 1.0,
                     points: [CalibrationPoint(known: 5, raw: 5.1), CalibrationPoint(known: 10, raw: 9.9)],
                     date: Date(timeIntervalSince1970: 1_796_000_000), osBuild: osBuild)
}

// MARK: Offscreen rendering

/// Draws a SwiftUI view through an `NSHostingView` in a borderless offscreen window (so AppKit
/// controls render too), on the window background colour the glass would sit over.
@MainActor enum ScaleRender {
    static func bitmap<V: View>(_ view: V, size: CGSize, dark: Bool = false, scale: CGFloat = 1) -> NSBitmapImageRep? {
        let root = view
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.scaleInertRendering, true)
            .frame(width: size.width, height: size.height)
            .background(dark ? Color(white: 0.16) : Color(white: 0.94))
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        host.layoutSubtreeIfNeeded()
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                         pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        window.contentView = nil
        return rep
    }

    /// Distinct colours on a sparse grid: a blank or failed render has very few.
    static func distinctColours(_ rep: NSBitmapImageRep) -> Int {
        var seen = Set<UInt32>()
        for y in stride(from: 0, to: rep.pixelsHigh, by: 5) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 5) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                seen.insert(UInt32(c.redComponent * 255) << 16 | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
            }
        }
        return seen.count
    }
}

extension SessionRig {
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
