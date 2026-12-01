import Testing
import Foundation
@testable import QalmSensors

@Suite struct AudioFormatTests {
    @Test func transportMapping() {
        #expect(AudioFormat.transportName(FourCC.value("bltn")) == "Built-in")
        #expect(AudioFormat.transportName(FourCC.value("blue")) == "Bluetooth")
        #expect(AudioFormat.transportName(FourCC.value("usb ")) == "USB")
        #expect(AudioFormat.transportName(FourCC.value("ccwd")) == "Continuity")
        #expect(AudioFormat.transportName(FourCC.value("zzzz")) == "zzzz")
        #expect(AudioFormat.transportName(FourCC.value("abc ")) == "abc")
    }

    @Test func dataSourceMapping() {
        #expect(AudioFormat.dataSourceName(FourCC.value("ispk")) == "Internal speakers")
        #expect(AudioFormat.dataSourceName(FourCC.value("hdpn")) == "Headphones")
        #expect(AudioFormat.dataSourceName(FourCC.value("imic")) == "Internal microphone")
    }

    @Test func latencyMath() throws {
        // Recorded on this Mac: 60 + 48 safety + 512 buffer at 48 kHz.
        let ms = try #require(AudioFormat.latencyMilliseconds(deviceLatency: 60, safetyOffset: 48, bufferFrames: 512, sampleRate: 48000))
        #expect(abs(ms - 620.0 / 48.0) < 0.0001)
        #expect(AudioFormat.latencyMilliseconds(deviceLatency: 1, safetyOffset: 1, bufferFrames: 1, sampleRate: 0) == nil)
    }

    @Test func volumeAndDecibels() throws {
        #expect(AudioFormat.percent(scalar: 0.0625) == 6.25)
        #expect(AudioFormat.percent(scalar: 1.2) == 100)
        #expect(AudioFormat.percent(scalar: -0.1) == 0)
        #expect(AudioFormat.percent(scalar: .nan) == nil)
        let db = try #require(AudioFormat.decibels(-47.6))
        #expect(abs(db + 47.6) < 0.001)
        #expect(AudioFormat.decibels(-.infinity) == nil)
        #expect(AudioFormat.decibels(3.0788658e35) == nil)   // AirPods answer with garbage
        #expect(AudioFormat.decibels(-14) == -14)
        #expect(AudioFormat.uniqueNames(["A", "B", "A"]) == ["A", "B"])
        #expect(AudioFormat.kilohertz(48000) == 48)
        #expect(AudioFormat.kilohertz(0) == nil)
    }

    @Test func clientsText() {
        #expect(AudioFormat.clientsText([]) == "None")
        #expect(AudioFormat.clientsText([.init(bundleID: "x", input: false, output: false)]) == "None")
        let text = AudioFormat.clientsText([
            .init(bundleID: "us.zoom.xos", input: true, output: false),
            .init(bundleID: "com.apple.Safari", input: false, output: true),
            .init(bundleID: "us.zoom.xos", input: false, output: true),
            .init(bundleID: "", input: true, output: true),
        ])
        #expect(text == "com.apple.Safari (out) · us.zoom.xos (in, out)")
    }
}
