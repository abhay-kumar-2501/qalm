import CoreAudio
import AudioToolbox
import Foundation
import QalmCore

/// Default devices, formats, level, "in use" and which apps use audio, from public CoreAudio
/// property reads (spec 4.5 "Audio", class P). Event-driven with `AudioObjectAddPropertyListenerBlock`
/// on a private serial queue; no timers. Listeners follow the default device: every change of the
/// default device, the device list or the process list re-registers the per-device listeners.
/// Strictly read-only: `AudioObjectSetPropertyData` is never called, no microphone permission needed.
final class AudioProbe: SensorProbe, @unchecked Sendable {
    static let id = "audio.coreaudio"
    static let isUndocumented = false
    static let title = "Audio devices, level and clients (CoreAudio)"
    static let metricIDs: [MetricID] = [
        "audio.output.device", "audio.input.device", "audio.devices", "audio.output.transport",
        "audio.output.dataSource", "audio.output.sampleRate", "audio.input.sampleRate",
        "audio.output.bitDepth", "audio.output.channels", "audio.output.bufferFrames", "audio.output.latency",
        "audio.output.volume", "audio.output.volumeDB", "audio.output.muted",
        "audio.input.gain", "audio.input.gainDB", "audio.input.muted", "audio.input.inUse", "audio.clients",
    ]

    var hasEvents: Bool { true }
    /// About 30 process objects and every device are read per sample (13 ms measured).
    var budget: TimeInterval { 0.050 }

    // Listener state: touched only on `queue` (and by start/stop through `queue.sync`).
    private let queue = DispatchQueue(label: "qalm.sensors.audio.listeners")
    private lazy var systemListeners = CoreAudioListeners(queue: queue)
    private lazy var dynamicListeners = CoreAudioListeners(queue: queue)
    private var emit: (@Sendable ([MetricReading]) -> Void)?

    func discover() -> [MetricDescriptor] {
        let src = MetricSource.publicAPI("CoreAudio AudioObjectGetPropertyData")
        let vol = MetricSource.publicAPI("AudioHardwareService VirtualMainVolume, CoreAudio volume properties")
        var out: [MetricDescriptor] = []
        if CoreAudioRead.defaultDevice(output: true) != nil {
            out += [
                .leaf("audio.output.device", "Output device", short: "OUT", unit: .none, source: src, maxDemand: .event, identifying: true),
                .leaf("audio.output.transport", "Output connection", short: "XPRT", unit: .none, source: src, maxDemand: .event),
                .leaf("audio.output.dataSource", "Output data source", short: "SRC", unit: .none, source: src, maxDemand: .event),
                .leaf("audio.output.sampleRate", "Output sample rate", short: "RATE", unit: .kilohertz, source: src, maxDemand: .event, digits: 1),
                .leaf("audio.output.bitDepth", "Output bit depth", short: "BITS", unit: .bits, source: src, maxDemand: .event),
                .leaf("audio.output.channels", "Output channels", short: "CH", unit: .count, source: src, maxDemand: .event),
                .leaf("audio.output.bufferFrames", "Output buffer", short: "BUF", unit: .frames, source: src, maxDemand: .event),
                .leaf("audio.output.latency", "Output latency", short: "LAT", unit: .milliseconds, source: src, maxDemand: .event, digits: 1,
                      note: "Device latency + safety offset + buffer, over the sample rate. Stream latency is not included"),
                .leaf("audio.output.volume", "Output volume", short: "VOL", unit: .percent, source: vol, maxDemand: .event,
                      range: 0...100, history: true),
                .leaf("audio.output.volumeDB", "Output volume (dB)", short: "VOLd", unit: .decibels, source: vol, maxDemand: .event, digits: 1,
                      note: "The fader position in decibels; macOS does not show it anywhere"),
                .leaf("audio.output.muted", "Output muted", short: "MUTE", unit: .none, source: vol, maxDemand: .event),
            ]
        }
        if CoreAudioRead.defaultDevice(output: false) != nil {
            out += [
                .leaf("audio.input.device", "Input device", short: "IN", unit: .none, source: src, maxDemand: .event, identifying: true),
                .leaf("audio.input.sampleRate", "Input sample rate", short: "RATE", unit: .kilohertz, source: src, maxDemand: .event, digits: 1),
                .leaf("audio.input.gain", "Input gain", short: "GAIN", unit: .percent, source: vol, maxDemand: .event, range: 0...100),
                .leaf("audio.input.gainDB", "Input gain (dB)", short: "GAdB", unit: .decibels, source: vol, maxDemand: .event, digits: 1),
                .leaf("audio.input.muted", "Input muted", short: "MUTE", unit: .none, source: vol, maxDemand: .event),
            ]
        }
        out += [
            .leaf("audio.devices", "Audio devices", short: "DEVS", unit: .none, source: src, maxDemand: .event, identifying: true,
                  note: "Device names can contain the owner's name"),
            .leaf("audio.input.inUse", "Microphone in use", short: "MIC", unit: .none,
                  source: .publicAPI("kAudioDevicePropertyDeviceIsRunningSomewhere"), maxDemand: .event),
            .leaf("audio.clients", "Apps using audio", short: "APPS", unit: .none,
                  source: .publicAPI("kAudioHardwarePropertyProcessObjectList"), maxDemand: .event,
                  note: "Which apps have the microphone or speakers open"),
        ]
        return out
    }

    func sample() -> [MetricReading] {
        let now = Date()
        var out: [MetricReading] = []
        let devices = CoreAudioRead.allDevices()
        let names = devices.compactMap { CoreAudioRead.string($0, kAudioObjectPropertyName) }
        out.append(.text("audio.devices", AudioFormat.uniqueNames(names).joined(separator: ", "), at: now))

        if let device = CoreAudioRead.defaultDevice(output: true) {
            out += Self.readOutput(device, at: now)
        }
        if let device = CoreAudioRead.defaultDevice(output: false) {
            out += Self.readInput(device, at: now)
        }
        let micRunning = devices.contains { device in
            Self.countsAsMicrophone(uid: CoreAudioRead.string(device, kAudioDevicePropertyDeviceUID),
                                    hasInput: CoreAudioRead.hasStreams(device, scope: kAudioObjectPropertyScopeInput),
                                    running: (CoreAudioRead.value(device, kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                                  as: UInt32(0)) ?? 0) != 0)
        }
        out.append(.flag("audio.input.inUse", micRunning, at: now))
        out.append(.text("audio.clients", AudioFormat.clientsText(Self.processEntries()), at: now))
        return out
    }

    /// qalm's own level meter (the Island's live music waveform) reads the playing app's sound
    /// through a private aggregate device whose UID starts with this. Its tap input is not a
    /// microphone: counting it would raise "Microphone in use · qalm" while music plays.
    static let ownLevelMeterUIDPrefix = "dev.qalm.levelmeter."

    /// A device counts toward "microphone in use" when it has input streams, runs, and is not
    /// qalm's own level meter.
    static func countsAsMicrophone(uid: String?, hasInput: Bool, running: Bool) -> Bool {
        guard hasInput, running else { return false }
        return !(uid?.hasPrefix(ownLevelMeterUIDPrefix) ?? false)
    }

    // MARK: Reads

    private static func readOutput(_ device: AudioObjectID, at now: Date) -> [MetricReading] {
        let scope = kAudioObjectPropertyScopeOutput
        var out: [MetricReading] = []
        if let name = CoreAudioRead.string(device, kAudioObjectPropertyName) {
            out.append(.text("audio.output.device", name, at: now))
        }
        if let code = CoreAudioRead.transport(device) {
            out.append(.text("audio.output.transport", AudioFormat.transportName(code), at: now))
        }
        if let code = CoreAudioRead.value(device, kAudioDevicePropertyDataSource, scope: scope, as: UInt32(0)) {
            out.append(.text("audio.output.dataSource", AudioFormat.dataSourceName(code), at: now))
        }
        let rate = CoreAudioRead.value(device, kAudioDevicePropertyNominalSampleRate, as: Float64(0))
        if let rate, let khz = AudioFormat.kilohertz(rate) {
            out.append(.number("audio.output.sampleRate", khz, at: now))
        }
        if let format = physicalFormat(device, scope: scope) {
            if format.mBitsPerChannel > 0 { out.append(.number("audio.output.bitDepth", Double(format.mBitsPerChannel), at: now)) }
            if format.mChannelsPerFrame > 0 { out.append(.number("audio.output.channels", Double(format.mChannelsPerFrame), at: now)) }
        }
        if let buffer = CoreAudioRead.value(device, kAudioDevicePropertyBufferFrameSize, as: UInt32(0)) {
            out.append(.number("audio.output.bufferFrames", Double(buffer), at: now))
            if let rate,
               let ms = AudioFormat.latencyMilliseconds(
                   deviceLatency: CoreAudioRead.value(device, kAudioDevicePropertyLatency, scope: scope, as: UInt32(0)) ?? 0,
                   safetyOffset: CoreAudioRead.value(device, kAudioDevicePropertySafetyOffset, scope: scope, as: UInt32(0)) ?? 0,
                   bufferFrames: buffer, sampleRate: rate) {
                out.append(.number("audio.output.latency", ms, at: now))
            }
        }
        return out + levelReadings(device, output: true, at: now)
    }

    /// The level, its decibels and mute of `device`: three property reads, all a volume key
    /// changes (the cheap path of a level listener, `handleLevelChange`).
    static func levelReadings(_ device: AudioObjectID, output: Bool, at now: Date) -> [MetricReading] {
        let scope = output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput
        let ids: (level: MetricID, db: MetricID, mute: MetricID) = output
            ? ("audio.output.volume", "audio.output.volumeDB", "audio.output.muted")
            : ("audio.input.gain", "audio.input.gainDB", "audio.input.muted")
        var out: [MetricReading] = []
        let scalar = CoreAudioRead.value(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope, as: Float32(0))
            ?? CoreAudioRead.firstValue(device, kAudioDevicePropertyVolumeScalar, scope: scope, as: Float32(0))
        if let scalar, let percent = AudioFormat.percent(scalar: scalar) {
            out.append(.number(ids.level, percent, at: now))
        }
        if let db = CoreAudioRead.firstValue(device, kAudioDevicePropertyVolumeDecibels, scope: scope, as: Float32(0)),
           let value = AudioFormat.decibels(db) {
            out.append(.number(ids.db, value, at: now))
        }
        if let mute = CoreAudioRead.firstValue(device, kAudioDevicePropertyMute, scope: scope, as: UInt32(0)) {
            out.append(.flag(ids.mute, mute != 0, at: now))
        }
        return out
    }

    private static func readInput(_ device: AudioObjectID, at now: Date) -> [MetricReading] {
        var out: [MetricReading] = []
        if let name = CoreAudioRead.string(device, kAudioObjectPropertyName) {
            out.append(.text("audio.input.device", name, at: now))
        }
        if let rate = CoreAudioRead.value(device, kAudioDevicePropertyNominalSampleRate, as: Float64(0)),
           let khz = AudioFormat.kilohertz(rate) {
            out.append(.number("audio.input.sampleRate", khz, at: now))
        }
        return out + levelReadings(device, output: false, at: now)
    }

    private static func physicalFormat(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> AudioStreamBasicDescription? {
        guard let stream = CoreAudioRead.objectIDs(device, kAudioDevicePropertyStreams, scope: scope).first else { return nil }
        return CoreAudioRead.value(stream, kAudioStreamPropertyPhysicalFormat, as: AudioStreamBasicDescription())
    }

    private static func processEntries() -> [AudioFormat.ProcessEntry] {
        CoreAudioRead.objectIDs(CoreAudioRead.system, kAudioHardwarePropertyProcessObjectList).compactMap { process in
            let input = (CoreAudioRead.value(process, kAudioProcessPropertyIsRunningInput, as: UInt32(0)) ?? 0) != 0
            let output = (CoreAudioRead.value(process, kAudioProcessPropertyIsRunningOutput, as: UInt32(0)) ?? 0) != 0
            guard input || output else { return nil }
            return AudioFormat.ProcessEntry(bundleID: CoreAudioRead.string(process, kAudioProcessPropertyBundleID) ?? "",
                                            input: input, output: output)
        }
    }

    // MARK: Events

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        queue.sync {
            self.emit = emit
            let changed: @Sendable () -> Void = { [weak self] in self?.handleChange() }
            let system = CoreAudioRead.system
            systemListeners.add(system, kAudioHardwarePropertyDefaultOutputDevice, handler: changed)
            systemListeners.add(system, kAudioHardwarePropertyDefaultInputDevice, handler: changed)
            systemListeners.add(system, kAudioHardwarePropertyDevices, handler: changed)
            systemListeners.add(system, kAudioHardwarePropertyProcessObjectList, handler: changed)
            registerDynamic()
        }
    }

    /// Which path a listener on a default device takes. A volume key changes only the level, its
    /// decibels and mute (each per channel and on the virtual main element, so one press fires
    /// several listeners): those take the cheap path, three reads and no re-registration, so every
    /// press of a held key arrives at once and in order. Anything else (format, streams, a device
    /// or the process list) takes the full sample and re-registers on the new defaults.
    enum ListenerPath: Equatable, Sendable { case level, full }

    static let levelSelectors: Set<AudioObjectPropertySelector> = [
        kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyVolumeDecibels, kAudioDevicePropertyMute,
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
    ]

    static func path(for selector: AudioObjectPropertySelector) -> ListenerPath {
        levelSelectors.contains(selector) ? .level : .full
    }

    func stopEvents() {
        queue.sync {
            systemListeners.removeAll()
            dynamicListeners.removeAll()
            emit = nil
        }
    }

    /// Runs on `queue`: re-register on the (possibly new) default devices, then publish.
    private func handleChange() {
        guard let emit else { return }
        registerDynamic()
        emit(sample())
    }

    /// Runs on `queue`: a level, decibel or mute change of a default device. Reads only those of
    /// the current defaults (the device itself is unchanged, or `handleChange` follows).
    private func handleLevelChange() {
        guard let emit else { return }
        let now = Date()
        var out: [MetricReading] = []
        if let device = CoreAudioRead.defaultDevice(output: true) { out += Self.levelReadings(device, output: true, at: now) }
        if let device = CoreAudioRead.defaultDevice(output: false) { out += Self.levelReadings(device, output: false, at: now) }
        if !out.isEmpty { emit(out) }
    }

    /// Listeners on the current default output and input devices, every input-capable device
    /// ("microphone in use") and every process object (running input/output).
    private func registerDynamic() {
        let changed: @Sendable () -> Void = { [weak self] in self?.handleChange() }
        let level: @Sendable () -> Void = { [weak self] in self?.handleLevelChange() }
        dynamicListeners.removeAll()
        let outputSelectors: [AudioObjectPropertySelector] = [
            kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyBufferFrameSize, kAudioDevicePropertyDataSource,
            kAudioDevicePropertyStreams, kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset,
            kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyVolumeDecibels, kAudioDevicePropertyMute,
            kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioStreamPropertyPhysicalFormat,
        ]
        for output in [true, false] {
            guard let device = CoreAudioRead.defaultDevice(output: output) else { continue }
            for selector in outputSelectors {
                dynamicListeners.add(device, selector, handler: Self.path(for: selector) == .level ? level : changed)
            }
        }
        for device in CoreAudioRead.allDevices() where CoreAudioRead.hasStreams(device, scope: kAudioObjectPropertyScopeInput) {
            dynamicListeners.add(device, kAudioDevicePropertyDeviceIsRunningSomewhere, handler: changed)
        }
        for process in CoreAudioRead.objectIDs(CoreAudioRead.system, kAudioHardwarePropertyProcessObjectList) {
            dynamicListeners.add(process, kAudioProcessPropertyIsRunningInput, handler: changed)
            dynamicListeners.add(process, kAudioProcessPropertyIsRunningOutput, handler: changed)
        }
    }
}
