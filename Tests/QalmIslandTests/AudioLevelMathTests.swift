import CoreAudio
import Foundation
import Testing
@testable import QalmIsland

/// The level math behind the live music waveform: RMS and peak of a block, clipping, NaN and
/// denormals, attack/release smoothing, the display scale, and the sink's buffer-list path.
@Suite struct AudioLevelMathTests {
    func block(_ samples: [Float]) -> AudioLevelMath.Block {
        var block = AudioLevelMath.Block()
        samples.withUnsafeBufferPointer { AudioLevelMath.accumulate($0, into: &block) }
        return block
    }

    func sine(amplitude: Float, frames: Int = 4800) -> [Float] {
        (0..<frames).map { amplitude * sinf(2 * .pi * 440 * Float($0) / 48_000) }
    }

    @Test func silenceIsZero() {
        let silent = block([Float](repeating: 0, count: 512))
        #expect(silent.rms == 0)
        #expect(silent.peak == 0)
        #expect(!silent.hasSignal)
        #expect(AudioLevelMath.Block().rms == 0)                  // empty block: no division by zero
    }

    @Test func rmsAndPeakOfKnownSignals() {
        let full = block(sine(amplitude: 1))
        #expect(abs(full.rms - 0.7071) < 0.001)
        #expect(full.peak > 0.999 && full.peak <= 1)
        let dc = block([Float](repeating: -0.5, count: 256))
        #expect(abs(dc.rms - 0.5) < 1e-6)
        #expect(dc.peak == 0.5)
        #expect(dc.hasSignal)
    }

    @Test func accumulatesAcrossBuffers() {
        var combined = AudioLevelMath.Block()
        [Float](repeating: 1, count: 100).withUnsafeBufferPointer { AudioLevelMath.accumulate($0, into: &combined) }
        [Float](repeating: 0, count: 300).withUnsafeBufferPointer { AudioLevelMath.accumulate($0, into: &combined) }
        #expect(combined.count == 400)
        #expect(abs(combined.rms - 0.5) < 1e-6)                    // sqrt(100 / 400)
        #expect(combined.peak == 1)
    }

    @Test func clippingNeverReadsAboveFullScale() {
        let clipped = block([2, -3, 1.5, -1.0001])
        #expect(clipped.peak == 1)
        #expect(clipped.rms == 1)
    }

    @Test func nonFiniteSamplesCountAsSilence() {
        let bad = block([.nan, .infinity, -.infinity, .signalingNaN])
        #expect(bad.rms == 0)
        #expect(bad.peak == 0)
        let mixed = block([.nan, 0.5, .infinity, -0.5])
        #expect(mixed.peak == 0.5)
        #expect(abs(mixed.rms - Float(sqrt(0.125))) < 1e-6)        // two 0.5s over four samples
        #expect(mixed.rms.isFinite)
    }

    @Test func denormalSamplesAreNotSignal() {
        let tiny = block([Float](repeating: Float.leastNonzeroMagnitude, count: 64))
        #expect(!tiny.hasSignal)
        #expect(tiny.rms.isFinite)
    }

    @Test func attackIsFasterThanRelease() {
        let up = AudioLevelMath.smooth(current: 0, target: 1, seconds: 0.01, attack: AudioLevelMath.rmsAttack,
                                       release: AudioLevelMath.rmsRelease)
        let down = AudioLevelMath.smooth(current: 1, target: 0, seconds: 0.01, attack: AudioLevelMath.rmsAttack,
                                         release: AudioLevelMath.rmsRelease)
        #expect(up > 0 && up < 1)
        #expect(down < 1 && down > 0)
        #expect(up > 1 - down)                                     // rose further than it fell
    }

    @Test func zeroTimeConstantJumpsAndZeroDurationHolds() {
        #expect(AudioLevelMath.smooth(current: 0.2, target: 0.9, seconds: 0.01, attack: 0, release: 1) == 0.9)
        #expect(AudioLevelMath.smooth(current: 0.2, target: 0.9, seconds: 0, attack: 0.1, release: 1) == 0.2)
        #expect(AudioLevelMath.smooth(current: 0.2, target: 0.9, seconds: .nan, attack: 0.1, release: 1) == 0.2)
    }

    @Test func smoothingConvergesAndFlushesToExactZero() {
        var level: Float = 1
        for _ in 0..<2000 {
            level = AudioLevelMath.smooth(current: level, target: 0, seconds: 0.01, attack: 0.03, release: 0.25)
            #expect(level == 0 || level >= AudioLevelMath.flushFloor)   // never a denormal tail
        }
        #expect(level == 0)
        var rising: Float = 0
        for _ in 0..<200 { rising = AudioLevelMath.smooth(current: rising, target: 0.8, seconds: 0.01, attack: 0.03, release: 0.25) }
        #expect(abs(rising - 0.8) < 1e-4)
    }

    @Test func smoothingSanitizesBadInputs() {
        #expect(AudioLevelMath.smooth(current: .nan, target: 0.5, seconds: 0.01, attack: 0, release: 0) == 0.5)
        #expect(AudioLevelMath.smooth(current: 0.5, target: .nan, seconds: 0.01, attack: 0, release: 0) == 0)
        #expect(AudioLevelMath.smooth(current: 0, target: 7, seconds: 0.01, attack: 0, release: 0) == 1)
        #expect(AudioLevelMath.smooth(current: 0, target: -1, seconds: 0.01, attack: 0, release: 0) == 0)
        #expect(AudioLevelMath.smooth(current: 0, target: Float.leastNonzeroMagnitude, seconds: 0.01, attack: 0, release: 0) == 0)
    }

    @Test func displayScaleIsSixtyDecibels() {
        #expect(AudioLevelMath.display(0) == 0)
        #expect(AudioLevelMath.display(-1) == 0)
        #expect(AudioLevelMath.display(.nan) == 0)
        #expect(AudioLevelMath.display(1) == 1)
        #expect(AudioLevelMath.display(4) == 1)
        #expect(AudioLevelMath.display(0.001) == 0)                 // -60 dBFS
        #expect(abs(AudioLevelMath.display(0.031623) - 0.5) < 0.001) // -30 dBFS
        #expect(AudioLevels(rms: 1, peak: 1).displayLevel == 1)
    }

    // MARK: Sink

    /// An AudioBufferList over `channels` (each its own buffer, or one interleaved buffer).
    func withBufferList(_ channels: [[Float]], interleaved: Bool, _ body: (UnsafeMutableAudioBufferListPointer) -> Void) {
        let storage: [[Float]] = interleaved
            ? [(0..<channels[0].count).flatMap { frame in channels.map { $0[frame] } }]
            : channels
        let pointers = storage.map { samples -> UnsafeMutablePointer<Float> in
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: samples.count)
            pointer.initialize(from: samples, count: samples.count)
            return pointer
        }
        let list = AudioBufferList.allocate(maximumBuffers: storage.count)
        for index in storage.indices {
            list[index] = AudioBuffer(mNumberChannels: interleaved ? UInt32(channels.count) : 1,
                                      mDataByteSize: UInt32(storage[index].count * MemoryLayout<Float>.size),
                                      mData: UnsafeMutableRawPointer(pointers[index]))
        }
        body(list)
        free(list.unsafeMutablePointer)
        pointers.forEach { $0.deallocate() }
    }

    @Test func sinkMeasuresInterleavedAndSeparateBuffers() {
        for interleaved in [true, false] {
            let sink = AudioLevelSink(sampleRate: 48_000)
            let left = [Float](repeating: 0.5, count: 480)
            let right = [Float](repeating: -0.5, count: 480)
            // Twenty 10 ms blocks: the RMS follower (30 ms attack) settles near 0.5.
            for _ in 0..<20 { withBufferList([left, right], interleaved: interleaved) { sink.ingest($0) } }
            #expect(sink.blockCount == 20)
            #expect(sink.hasHeardSignal)
            #expect(sink.levels.peak == 0.5)                         // instant attack
            #expect(abs(sink.levels.rms - 0.5) < 0.005)
        }
    }

    @Test func sinkOnSilenceHearsNothingAndDecays() {
        let sink = AudioLevelSink(sampleRate: 48_000)
        let zeros = [Float](repeating: 0, count: 512)
        for _ in 0..<5 { withBufferList([zeros, zeros], interleaved: false) { sink.ingest($0) } }
        #expect(!sink.hasHeardSignal)
        #expect(sink.levels == .silent)
        sink.ingest(block([1, -1, 1, -1]), seconds: 0.01)
        #expect(sink.hasHeardSignal)
        let loud = sink.levels.peak
        for _ in 0..<100 { sink.ingest(block(zeros), seconds: 0.0107) }
        #expect(sink.levels.peak < loud)
        #expect(sink.hasHeardSignal)                                   // sticky
    }

    @Test func sinkIgnoresEmptyBuffersAndBadSampleRates() {
        let sink = AudioLevelSink(sampleRate: .nan)
        #expect(sink.sampleRate == 48_000)
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 0, mData: nil)
        sink.ingest(list)
        free(list.unsafeMutablePointer)
        #expect(sink.levels == .silent)
        #expect(!sink.hasHeardSignal)
    }
}
