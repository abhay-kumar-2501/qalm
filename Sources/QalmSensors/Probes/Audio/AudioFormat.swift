import Foundation

/// Pure conversions for the audio probes, unit-tested without CoreAudio.
enum AudioFormat {
    /// `kAudioDevicePropertyTransportType` FourCC to words. Unknown codes show the FourCC itself.
    static func transportName(_ code: UInt32) -> String {
        switch FourCC.string(code) {
        case "bltn": "Built-in"
        case "blue": "Bluetooth"
        case "blea": "Bluetooth LE"
        case "usb ": "USB"
        case "ccwd": "Continuity"
        case "airp": "AirPlay"
        case "hdmi": "HDMI"
        case "dprt": "DisplayPort"
        case "thun": "Thunderbolt"
        case "1394": "FireWire"
        case "pci ": "PCI"
        case "virt": "Virtual"
        case "grup", "fgrp": "Aggregate"
        case "unkn": "Unknown"
        case let other: other.trimmingCharacters(in: .whitespaces)
        }
    }

    /// `kAudioDevicePropertyDataSource` FourCC to words.
    static func dataSourceName(_ code: UInt32) -> String {
        switch FourCC.string(code) {
        case "ispk": "Internal speakers"
        case "hdpn": "Headphones"
        case "imic": "Internal microphone"
        case "ehpn": "External headphones"
        case "emic": "External microphone"
        case "line": "Line"
        case "spdf": "Digital"
        case let other: other.trimmingCharacters(in: .whitespaces)
        }
    }

    /// Milliseconds: device latency + safety offset + buffer, in frames, over the sample rate.
    /// nil when the rate is not positive. Stream latency is not included (spec 4.5).
    static func latencyMilliseconds(deviceLatency: UInt32, safetyOffset: UInt32, bufferFrames: UInt32,
                                    sampleRate: Double) -> Double? {
        guard sampleRate > 0 else { return nil }
        let frames = Double(deviceLatency) + Double(safetyOffset) + Double(bufferFrames)
        return frames / sampleRate * 1000
    }

    /// Scalar 0...1 to percent 0...100; nil for NaN.
    static func percent(scalar: Float32) -> Double? {
        guard scalar.isFinite else { return nil }
        return Double(min(max(scalar, 0), 1)) * 100
    }

    /// dB as reported; nil for NaN, -infinity (a silent fader) and implausible values: some
    /// Bluetooth devices answer the property with garbage (3e35 seen with AirPods).
    static func decibels(_ value: Float32) -> Double? {
        value.isFinite && (-200...60).contains(value) ? Double(value) : nil
    }

    /// Device names for `audio.devices`: a device with input and output halves lists once.
    static func uniqueNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    static func kilohertz(_ hertz: Double) -> Double? { hertz > 0 ? hertz / 1000 : nil }

    struct ProcessEntry: Equatable {
        var bundleID: String
        var input: Bool
        var output: Bool
    }

    /// "com.apple.Safari (out) · us.zoom.xos (in, out)"; "None" when nothing runs. Processes
    /// without a bundle ID are skipped; the same bundle (helpers) is merged.
    static func clientsText(_ entries: [ProcessEntry]) -> String {
        var merged: [String: (input: Bool, output: Bool)] = [:]
        for e in entries where (e.input || e.output) && !e.bundleID.isEmpty {
            let old = merged[e.bundleID] ?? (false, false)
            merged[e.bundleID] = (old.input || e.input, old.output || e.output)
        }
        guard !merged.isEmpty else { return "None" }
        return merged.keys.sorted().map { key in
            let m = merged[key]!
            let roles = [m.input ? "in" : nil, m.output ? "out" : nil].compactMap { $0 }.joined(separator: ", ")
            return "\(key) (\(roles))"
        }.joined(separator: " · ")
    }
}
