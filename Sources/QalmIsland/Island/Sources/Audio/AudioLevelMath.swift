import Foundation

/// The two numbers the music waveform draws: smoothed RMS and peak, linear, 0...1 (1 = full
/// scale). Nothing else about the audio ever leaves the realtime callback.
struct AudioLevels: Equatable, Sendable {
    var rms: Float
    var peak: Float

    static let silent = AudioLevels(rms: 0, peak: 0)

    /// RMS on a -60 dBFS...0 dBFS scale mapped to 0...1, for drawing.
    var displayLevel: Float { AudioLevelMath.display(rms) }
    /// Peak on the same scale.
    var displayPeak: Float { AudioLevelMath.display(peak) }
}

/// Pure level math, safe for the realtime thread: no allocation, no locks, no Objective-C, no
/// Swift runtime calls beyond plain arithmetic and `expf`/`log10f`.
enum AudioLevelMath {
    /// Below this a smoothed level is flushed to exactly 0 (no denormals, no endless tail).
    static let flushFloor: Float = 1e-9
    /// A block whose peak reaches this (about -120 dBFS) carries real signal. A tap without the
    /// System Audio Recording permission delivers exact zeros, so this separates the two.
    static let signalThreshold: Float = 1e-6
    /// The quietest level `display` draws above zero.
    static let displayFloorDB: Float = -60

    /// Rise and fall times, in seconds.
    static let rmsAttack: Float = 0.03
    static let rmsRelease: Float = 0.25
    static let peakAttack: Float = 0
    static let peakRelease: Float = 0.6

    /// One callback's worth of samples, reduced.
    struct Block: Equatable, Sendable {
        var sumSquares: Double = 0
        var count: Int = 0
        var peak: Float = 0

        var rms: Float { count > 0 ? Float((sumSquares / Double(count)).squareRoot()) : 0 }
        var hasSignal: Bool { peak >= AudioLevelMath.signalThreshold }
    }

    /// Adds `samples` to `block`. A non-finite sample (NaN, ±inf) counts as silence and a sample
    /// past full scale counts as full scale (clipping never reads above 1).
    @inline(__always)
    static func accumulate(_ samples: UnsafeBufferPointer<Float>, into block: inout Block) {
        var sum = 0.0
        var peak = block.peak
        for sample in samples {
            let magnitude = sample.isFinite ? min(abs(sample), 1) : 0
            sum += Double(magnitude * magnitude)
            if magnitude > peak { peak = magnitude }
        }
        block.sumSquares += sum
        block.count += samples.count
        block.peak = peak
    }

    /// One-pole attack/release follower: moves `current` toward `target` over `seconds` of audio,
    /// with time constant `attack` when rising and `release` when falling (0 = jump). The result
    /// is finite, in 0...1, and flushed to 0 below `flushFloor`.
    @inline(__always)
    static func smooth(current: Float, target: Float, seconds: Float, attack: Float, release: Float) -> Float {
        let from = current.isFinite ? min(max(current, 0), 1) : 0
        let to = target.isFinite ? min(max(target, 0), 1) : 0
        let tau = to > from ? attack : release
        let next: Float
        if tau <= 0 {
            next = to
        } else if !(seconds > 0) || !seconds.isFinite {
            next = from
        } else {
            let coefficient = 1 - expf(-seconds / tau)
            next = from + (to - from) * coefficient
        }
        return next >= flushFloor ? min(next, 1) : 0
    }

    /// Linear level to 0...1 on a `displayFloorDB`...0 dBFS scale.
    static func display(_ linear: Float) -> Float {
        guard linear.isFinite, linear > 0 else { return 0 }
        let db = 20 * log10f(min(linear, 1))
        return min(max((db - displayFloorDB) / -displayFloorDB, 0), 1)
    }
}
