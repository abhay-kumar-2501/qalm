import CoreAudio
import AudioToolbox
import Foundation
import QalmCore

/// Default devices, formats, level, "in use" and which apps use audio, from public CoreAudio
/// property reads (spec 4.5 "Audio", class P). Event-driven with `AudioObjectAddPropertyListenerBlock`
/// on a private serial queue; no timers. Listeners follow the default device: a change of the
/// default device, the device list or the process list diffs the objects to watch and adds or
/// removes the listeners of only the objects that came or went (an app starting a sound adds
/// two listeners, not all of them again). Changes other than the level arrive in bursts (an app
/// starting audio fires 3 to 5 listeners), so they are collected for `coalesce` seconds into one
/// read: a full sample only when a device or its format changed, otherwise just "microphone in
/// use" and "apps using audio". Level, decibel and mute changes are read at once.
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

    /// What the probe reads and listens through: CoreAudio (`live`), or fakes in tests so no real
    /// listener is installed and no device is read.
    struct Backend: Sendable {
        /// The full read (`sample()`).
        var sample: @Sendable () -> [MetricReading]
        /// "Microphone in use" and "apps using audio" only: what an app starting or stopping
        /// a sound changes.
        var activity: @Sendable () -> [MetricReading]
        /// The level, decibels and mute of the current default devices.
        var levels: @Sendable () -> [MetricReading]
        /// The objects the per-device listeners watch.
        var topology: @Sendable () -> Topology
        var makeListeners: @Sendable (DispatchQueue) -> any AudioListenerInstalling
        /// Runs `work` on the queue after a delay (one-shot, never repeating).
        var after: @Sendable (DispatchQueue, TimeInterval, @escaping @Sendable () -> Void) -> Void

        static let live = Backend(
            sample: { AudioProbe.liveSample() },
            activity: { AudioProbe.liveActivity() },
            levels: { AudioProbe.liveLevels() },
            topology: { AudioProbe.liveTopology() },
            makeListeners: { CoreAudioListeners(queue: $0) },
            after: { queue, delay, work in queue.asyncAfter(deadline: .now() + delay, execute: work) })
    }

    /// The default devices, the input-capable devices and the process objects: what the
    /// per-device listeners are installed on. Listeners change only where this changed.
    struct Topology: Equatable, Sendable {
        var output: AudioObjectID?
        var input: AudioObjectID?
        var inputDevices: [AudioObjectID] = []
        var processes: [AudioObjectID] = []
    }

    /// A burst of non-level changes is read once, this long after its first change.
    static let coalesce: TimeInterval = 0.1

    // Listener state: touched only on `queue` (and by start/stop through `queue.sync`).
    private let queue = DispatchQueue(label: "qalm.sensors.audio.listeners")
    private let backend: Backend
    private lazy var systemListeners = backend.makeListeners(queue)
    private lazy var dynamicListeners = backend.makeListeners(queue)
    private var emit: (@Sendable ([MetricReading]) -> Void)?
    private var registered: Topology?
    /// The listener groups installed on `dynamicListeners`.
    private var installed: Set<AudioListenerKey> = []
    private var registrations = 0
    private var flushPending = false
    private var flushReregisters = false
    /// The burst needs the full sample (a device or its format changed), not just the activity.
    private var flushFull = false
    /// Bumped by start and stop, so a read scheduled before a stop never runs after it.
    private var epoch = 0

    init(backend: Backend = .live) {
        self.backend = backend
    }

    /// How many times the per-device listeners changed (tests). Not from `queue`.
    var registrationCount: Int { queue.sync { registrations } }

    func discover() -> [MetricDescriptor] {
        let src = MetricSource.publicAPI("CoreAudio AudioObjectGetPropertyData")
        let vol = MetricSource.publicAPI("AudioHardwareService VirtualMainVolume, CoreAudio volume properties")
        // Every leaf is declared even with no device right now: a USB mic or an output plugged in
        // later shows up through the listeners without a rediscovery. No input reads "None".
        return [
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
            .leaf("audio.input.device", "Input device", short: "IN", unit: .none, source: src, maxDemand: .event, identifying: true),
            .leaf("audio.input.sampleRate", "Input sample rate", short: "RATE", unit: .kilohertz, source: src, maxDemand: .event, digits: 1),
            .leaf("audio.input.gain", "Input gain", short: "GAIN", unit: .percent, source: vol, maxDemand: .event, range: 0...100),
            .leaf("audio.input.gainDB", "Input gain (dB)", short: "GAdB", unit: .decibels, source: vol, maxDemand: .event, digits: 1),
            .leaf("audio.input.muted", "Input muted", short: "MUTE", unit: .none, source: vol, maxDemand: .event),
            .leaf("audio.devices", "Audio devices", short: "DEVS", unit: .none, source: src, maxDemand: .event, identifying: true,
                  note: "Device names can contain the owner's name"),
            .leaf("audio.input.inUse", "Microphone in use", short: "MIC", unit: .none,
                  source: .publicAPI("kAudioDevicePropertyDeviceIsRunningSomewhere"), maxDemand: .event),
            .leaf("audio.clients", "Apps using audio", short: "APPS", unit: .none,
                  source: .publicAPI("kAudioHardwarePropertyProcessObjectList"), maxDemand: .event,
                  note: "Which apps have the microphone or speakers open"),
        ]
    }

    func sample() -> [MetricReading] { backend.sample() }

    /// The CoreAudio read behind `sample()`.
    static func liveSample() -> [MetricReading] {
        let now = Date()
        var out: [MetricReading] = []
        let all = CoreAudioRead.allDevices().map { device in
            (id: device, uid: CoreAudioRead.string(device, kAudioDevicePropertyDeviceUID), hidden: isHidden(device))
        }
        let names = listedNames(all.map { (name: CoreAudioRead.string($0.id, kAudioObjectPropertyName), uid: $0.uid, hidden: $0.hidden) })
        out.append(.text("audio.devices", names.joined(separator: ", "), at: now))
        let devices = all.filter { !OwnAudioDevices.isExcluded(uid: $0.uid, hidden: $0.hidden) }

        if let device = CoreAudioRead.defaultDevice(output: true) {
            out += Self.readOutput(device, at: now)
        }
        out += inputReadings(CoreAudioRead.defaultDevice(output: false), at: now)
        return out + activityReadings(devices.map { ($0.id, $0.uid, $0.hidden) }, at: now)
    }

    /// The live `Backend.activity`: whether a microphone runs and which apps use audio.
    static func liveActivity() -> [MetricReading] {
        let devices = CoreAudioRead.allDevices().map { device in
            (id: device, uid: CoreAudioRead.string(device, kAudioDevicePropertyDeviceUID), hidden: isHidden(device))
        }
        return activityReadings(devices.filter { !OwnAudioDevices.isExcluded(uid: $0.uid, hidden: $0.hidden) },
                                at: Date())
    }

    /// `audio.input.inUse` and `audio.clients`, from the devices qalm does not exclude.
    private static func activityReadings(_ devices: [(id: AudioObjectID, uid: String?, hidden: Bool)],
                                         at now: Date) -> [MetricReading] {
        let micRunning = devices.contains { device in
            Self.countsAsMicrophone(uid: device.uid, hidden: device.hidden,
                                    hasInput: CoreAudioRead.hasStreams(device.id, scope: kAudioObjectPropertyScopeInput),
                                    running: (CoreAudioRead.value(device.id, kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                                  as: UInt32(0)) ?? 0) != 0)
        }
        return [.flag("audio.input.inUse", micRunning, at: now),
                .text("audio.clients", AudioFormat.clientsText(Self.processEntries()), at: now)]
    }

    /// `audio.input.device` when the Mac has no input device (no built-in mic, nothing plugged in).
    static let noInput = "None"

    /// The input readings of the default input device; with none, "None", so a mic that was
    /// unplugged stops showing.
    static func inputReadings(_ device: AudioObjectID?, at now: Date) -> [MetricReading] {
        guard let device else { return [.text("audio.input.device", noInput, at: now)] }
        return readInput(device, at: now)
    }

    /// qalm's own level meter (the Island's live music waveform) reads the playing app's sound
    /// through a private aggregate device whose UID starts with this. Its tap input is not a
    /// microphone: counting it would raise "Microphone in use · qalm" while music plays.
    static let ownLevelMeterUIDPrefix = OwnAudioDevices.levelMeterUIDPrefix

    /// A device counts toward "microphone in use" when it has input streams, runs, and is
    /// neither qalm's own level meter nor hidden.
    static func countsAsMicrophone(uid: String?, hidden: Bool = false, hasInput: Bool, running: Bool) -> Bool {
        guard hasInput, running else { return false }
        return !OwnAudioDevices.isExcluded(uid: uid, hidden: hidden)
    }

    /// The names `audio.devices` lists: never qalm's own level meter or a hidden device.
    static func listedNames(_ devices: [(name: String?, uid: String?, hidden: Bool)]) -> [String] {
        AudioFormat.uniqueNames(devices.filter { !OwnAudioDevices.isExcluded(uid: $0.uid, hidden: $0.hidden) }
            .compactMap { $0.name })
    }

    /// `kAudioDevicePropertyIsHidden`.
    private static func isHidden(_ device: AudioObjectID) -> Bool {
        (CoreAudioRead.value(device, kAudioDevicePropertyIsHidden, as: UInt32(0)) ?? 0) != 0
    }

    /// True for qalm's own level meter and hidden devices: never listed, watched or counted.
    private static func isExcluded(_ device: AudioObjectID) -> Bool {
        OwnAudioDevices.isExcluded(uid: CoreAudioRead.string(device, kAudioDevicePropertyDeviceUID), hidden: isHidden(device))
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
            epoch += 1
            let devices: @Sendable () -> Void = { [weak self] in self?.changed(reregister: true, full: true) }
            let processes: @Sendable () -> Void = { [weak self] in self?.changed(reregister: true, full: false) }
            for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice,
                             kAudioHardwarePropertyDevices, kAudioHardwarePropertyProcessObjectList] {
                systemListeners.add(CoreAudioRead.system, selector, scope: kAudioObjectPropertyScopeWildcard, key: .system,
                                    handler: selector == kAudioHardwarePropertyProcessObjectList ? processes : devices)
            }
            registerDynamic(backend.topology())
        }
    }

    /// Which path a listener on a default device takes. A volume key changes only the level, its
    /// decibels and mute (each per channel and on the virtual main element, so one press fires
    /// several listeners): those take the cheap path, three reads, no re-registration and no
    /// delay, so every press of a held key arrives at once and in order. A format change takes
    /// the full sample, collected over `coalesce`; a change of a default device's streams also
    /// re-checks the watched devices (it may have gained an input). Running state (a device or an
    /// app starting or stopping a sound) reads only the activity.
    enum ListenerPath: Equatable, Sendable { case level, full }

    static let levelSelectors: Set<AudioObjectPropertySelector> = [
        kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyVolumeDecibels, kAudioDevicePropertyMute,
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
    ]

    static func path(for selector: AudioObjectPropertySelector) -> ListenerPath {
        levelSelectors.contains(selector) ? .level : .full
    }

    /// The properties watched on each default device.
    static let deviceSelectors: [AudioObjectPropertySelector] = [
        kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyBufferFrameSize, kAudioDevicePropertyDataSource,
        kAudioDevicePropertyStreams, kAudioDevicePropertyLatency, kAudioDevicePropertySafetyOffset,
        kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyVolumeDecibels, kAudioDevicePropertyMute,
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioStreamPropertyPhysicalFormat,
    ]

    func stopEvents() {
        queue.sync {
            systemListeners.removeAll()
            dynamicListeners.removeAll()
            installed = []
            registered = nil
            emit = nil
            flushPending = false
            flushReregisters = false
            flushFull = false
            epoch += 1
        }
    }

    /// Runs on `queue`: something other than a level changed (`reregister` when it was the default
    /// devices, the device list or the process list; `full` when a device or its format changed,
    /// not only who is running). The whole burst is read once, `coalesce` seconds after its first
    /// change, with at most one listener diff.
    private func changed(reregister: Bool, full: Bool) {
        guard emit != nil else { return }
        flushReregisters = flushReregisters || reregister
        flushFull = flushFull || full
        guard !flushPending else { return }
        flushPending = true
        let epoch = self.epoch
        backend.after(queue, Self.coalesce) { [weak self] in self?.flush(epoch) }
    }

    /// Runs on `queue`: follow the watched objects if they changed, then publish.
    private func flush(_ epoch: Int) {
        guard epoch == self.epoch, flushPending, let emit else { return }
        flushPending = false
        if flushReregisters {
            flushReregisters = false
            let topology = backend.topology()
            if topology != registered { registerDynamic(topology) }
        }
        let full = flushFull
        flushFull = false
        let out = full ? backend.sample() : backend.activity()
        if !out.isEmpty { emit(out) }
    }

    /// Runs on `queue`: a level, decibel or mute change of a default device. Reads only those of
    /// the current defaults (the device itself is unchanged, or a re-registration follows).
    private func handleLevelChange() {
        guard let emit else { return }
        let out = backend.levels()
        if !out.isEmpty { emit(out) }
    }

    /// The level readings of the current default devices (the live `Backend.levels`).
    static func liveLevels() -> [MetricReading] {
        let now = Date()
        var out: [MetricReading] = []
        if let device = CoreAudioRead.defaultDevice(output: true) { out += levelReadings(device, output: true, at: now) }
        if let device = CoreAudioRead.defaultDevice(output: false) { out += levelReadings(device, output: false, at: now) }
        return out
    }

    /// The live `Backend.topology`: qalm's own level meter and hidden devices are not watched.
    static func liveTopology() -> Topology {
        Topology(output: CoreAudioRead.defaultDevice(output: true),
                 input: CoreAudioRead.defaultDevice(output: false),
                 inputDevices: CoreAudioRead.allDevices().filter {
                     CoreAudioRead.hasStreams($0, scope: kAudioObjectPropertyScopeInput) && !isExcluded($0)
                 },
                 processes: CoreAudioRead.objectIDs(CoreAudioRead.system, kAudioHardwarePropertyProcessObjectList))
    }

    /// The listener groups `topology` needs: the default output and input devices, every
    /// input-capable device ("microphone in use") and every process object (running input/output).
    static func listenerKeys(_ topology: Topology) -> Set<AudioListenerKey> {
        var keys: Set<AudioListenerKey> = []
        for device in [topology.output, topology.input].compactMap({ $0 }) { keys.insert(.device(device)) }
        for device in topology.inputDevices { keys.insert(.running(device)) }
        for process in topology.processes { keys.insert(.process(process)) }
        return keys
    }

    /// Runs on `queue`: removes the listeners of objects that went and adds them for objects
    /// that came. Everything else keeps its listeners.
    private func registerDynamic(_ topology: Topology) {
        registered = topology
        let wanted = Self.listenerKeys(topology)
        let gone = installed.subtracting(wanted)
        let new = wanted.subtracting(installed)
        guard !gone.isEmpty || !new.isEmpty else { return }
        registrations += 1
        for key in gone { dynamicListeners.remove(key) }
        for key in new { install(key) }
        installed = wanted
    }

    /// Runs on `queue`: the listeners of one group.
    private func install(_ key: AudioListenerKey) {
        let changed: @Sendable () -> Void = { [weak self] in self?.changed(reregister: false, full: true) }
        let structure: @Sendable () -> Void = { [weak self] in self?.changed(reregister: true, full: true) }
        let activity: @Sendable () -> Void = { [weak self] in self?.changed(reregister: false, full: false) }
        let level: @Sendable () -> Void = { [weak self] in self?.handleLevelChange() }
        let wildcard = kAudioObjectPropertyScopeWildcard
        switch key {
        case .system:
            break
        case .device(let device):
            for selector in Self.deviceSelectors {
                let handler = Self.path(for: selector) == .level ? level
                    : selector == kAudioDevicePropertyStreams ? structure : changed
                dynamicListeners.add(device, selector, scope: wildcard, key: key, handler: handler)
            }
        case .running(let device):
            dynamicListeners.add(device, kAudioDevicePropertyDeviceIsRunningSomewhere, scope: wildcard, key: key,
                                 handler: activity)
        case .process(let process):
            dynamicListeners.add(process, kAudioProcessPropertyIsRunningInput, scope: wildcard, key: key, handler: activity)
            dynamicListeners.add(process, kAudioProcessPropertyIsRunningOutput, scope: wildcard, key: key, handler: activity)
        }
    }
}

/// Installs and removes CoreAudio property listeners on the probe's queue (`CoreAudioListeners`
/// live; a recording fake in tests), in groups. Used only from that queue.
protocol AudioListenerInstalling: AnyObject {
    func add(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope, key: AudioListenerKey, handler: @escaping @Sendable () -> Void)
    /// Removes every listener of one group.
    func remove(_ key: AudioListenerKey)
    func removeAll()
}

extension CoreAudioListeners: AudioListenerInstalling {}
