import CoreAudio
import Foundation
import Synchronization

/// Where the realtime callback leaves its levels and the main actor picks them up.
///
/// - One writer (the tap's IO thread) and one reader (the main actor's publish tick). The writer
///   only loads its own previous values and stores new ones; the reader only loads. Every field
///   is an `Atomic`, so there is no lock, no allocation and no retain on the realtime path.
/// - Only the smoothed RMS and peak are kept. Samples are read once, in place, in the buffers
///   Core Audio hands the callback, and never copied, buffered, stored or sent anywhere.
final class AudioLevelSink: Sendable {
    /// The tap's sample rate, for turning a block's frame count into seconds.
    let sampleRate: Double

    private let rmsBits = Atomic<UInt32>(0)
    private let peakBits = Atomic<UInt32>(0)
    private let blocks = Atomic<UInt64>(0)
    private let heard = Atomic<Bool>(false)

    init(sampleRate: Double) {
        self.sampleRate = sampleRate.isFinite && sampleRate > 0 ? sampleRate : 48_000
    }

    // MARK: Realtime side (nonisolated)

    /// Measures one IO block in place. Called on the tap's realtime thread.
    func ingest(_ buffers: UnsafeMutableAudioBufferListPointer) {
        var block = AudioLevelMath.Block()
        var frames = 0
        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            AudioLevelMath.accumulate(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: count),
                                      into: &block)
            frames = max(frames, count / max(1, Int(buffer.mNumberChannels)))
        }
        ingest(block, seconds: Float(Double(frames) / sampleRate))
    }

    /// Folds one reduced block, `seconds` long, into the smoothed levels.
    func ingest(_ block: AudioLevelMath.Block, seconds: Float) {
        let rms = AudioLevelMath.smooth(current: Float(bitPattern: rmsBits.load(ordering: .relaxed)), target: block.rms,
                                        seconds: seconds, attack: AudioLevelMath.rmsAttack,
                                        release: AudioLevelMath.rmsRelease)
        let peak = AudioLevelMath.smooth(current: Float(bitPattern: peakBits.load(ordering: .relaxed)), target: block.peak,
                                         seconds: seconds, attack: AudioLevelMath.peakAttack,
                                         release: AudioLevelMath.peakRelease)
        rmsBits.store(rms.bitPattern, ordering: .relaxed)
        peakBits.store(peak.bitPattern, ordering: .relaxed)
        if block.hasSignal, !heard.load(ordering: .relaxed) { heard.store(true, ordering: .relaxed) }
        blocks.wrappingAdd(1, ordering: .releasing)
    }

    // MARK: Reader side

    /// The latest smoothed levels.
    var levels: AudioLevels {
        _ = blocks.load(ordering: .acquiring)
        return AudioLevels(rms: Float(bitPattern: rmsBits.load(ordering: .relaxed)),
                           peak: Float(bitPattern: peakBits.load(ordering: .relaxed)))
    }

    /// True once any block carried real signal (a tap without permission only ever delivers zeros).
    var hasHeardSignal: Bool { heard.load(ordering: .relaxed) }

    /// The smoothed peak carries signal now (it decays within about a second of silence).
    var hasRecentSignal: Bool { Float(bitPattern: peakBits.load(ordering: .relaxed)) > AudioLevelMath.signalThreshold }

    /// Blocks measured so far.
    var blockCount: UInt64 { blocks.load(ordering: .relaxed) }
}
