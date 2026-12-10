import AudioToolbox
import CoreAudio
import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmSensors

/// Listeners the audio probe installs, recorded instead of registered with CoreAudio.
final class FakeAudioListeners: AudioListenerInstalling, @unchecked Sendable {
    struct Entry {
        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
        let key: AudioListenerKey
        let handler: @Sendable () -> Void
    }

    let queue: DispatchQueue
    /// Touched on `queue` only (the probe calls in from there; the test goes through `queue.sync`).
    private var entries: [Entry] = []
    private var added = 0
    private var removed = 0

    init(queue: DispatchQueue) { self.queue = queue }

    func add(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope, key: AudioListenerKey, handler: @escaping @Sendable () -> Void) {
        added += 1
        entries.append(Entry(object: object, selector: selector, key: key, handler: handler))
    }

    func remove(_ key: AudioListenerKey) {
        removed += entries.filter { $0.key == key }.count
        entries.removeAll { $0.key == key }
    }

    func removeAll() {
        removed += entries.count
        entries.removeAll()
    }

    var count: Int { queue.sync { entries.count } }
    /// Listeners added and removed so far (one per object and property).
    var adds: Int { queue.sync { added } }
    var removals: Int { queue.sync { removed } }
    var keys: Set<AudioListenerKey> { queue.sync { Set(entries.map(\.key)) } }

    /// Fires every listener on `selector` on the probe's queue, as CoreAudio does.
    func fire(_ selector: AudioObjectPropertySelector) {
        let handlers = queue.sync { entries.filter { $0.selector == selector }.map(\.handler) }
        for handler in handlers { queue.sync { handler() } }
    }

    /// Fires them from whatever thread calls this, without waiting for the probe's queue to be
    /// free: CoreAudio delivers on the probe's queue, so the handler is queued there.
    func fireAsync(_ selector: AudioObjectPropertySelector) {
        let handlers = queue.sync { entries.filter { $0.selector == selector }.map(\.handler) }
        for handler in handlers { queue.async { handler() } }
    }
}

/// A fake CoreAudio for `AudioProbe.Backend`: no device is read, no listener is installed, and
/// the coalescing delay runs only when the test says so (or, with `realDelay`, on the probe's
/// queue as in the app). `readCost` makes every full and activity read take that long, like a
/// busy coreaudiod.
final class FakeAudio: @unchecked Sendable {
    private let state = Mutex(State())
    private let realDelay: Bool
    private let readCost: TimeInterval

    init(realDelay: Bool = false, readCost: TimeInterval = 0) {
        self.realDelay = realDelay
        self.readCost = readCost
    }
    struct State {
        var topology = AudioProbe.Topology(output: 10, input: 20, inputDevices: [20], processes: [100])
        var samples = 0
        var activityReads = 0
        var levelReads = 0
        var made: [FakeAudioListeners] = []
        var scheduled: [(DispatchQueue, @Sendable () -> Void)] = []
    }

    var topology: AudioProbe.Topology {
        get { state.withLock { $0.topology } }
        set { state.withLock { $0.topology = newValue } }
    }
    var samples: Int { state.withLock { $0.samples } }
    var activityReads: Int { state.withLock { $0.activityReads } }
    var levelReads: Int { state.withLock { $0.levelReads } }
    var scheduledCount: Int { state.withLock { $0.scheduled.count } }
    /// True once the probe made both listener sets (it started listening).
    var isListening: Bool { state.withLock { $0.made.count >= 2 } }
    /// The first listener set made is the system one, the second the per-device one.
    var system: FakeAudioListeners { state.withLock { $0.made[0] } }
    var devices: FakeAudioListeners { state.withLock { $0.made[1] } }

    var backend: AudioProbe.Backend {
        AudioProbe.Backend(
            sample: { [self] in
                if readCost > 0 { Thread.sleep(forTimeInterval: readCost) }
                state.withLock { $0.samples += 1 }
                return [.text("audio.output.device", "Speakers")]
            },
            activity: { [self] in
                if readCost > 0 { Thread.sleep(forTimeInterval: readCost) }
                state.withLock { $0.activityReads += 1 }
                return [.text("audio.clients", "Music (output)")]
            },
            levels: { [self] in
                state.withLock { $0.levelReads += 1 }
                return [.number("audio.output.volume", 50)]
            },
            topology: { [self] in topology },
            makeListeners: { [self] queue in
                let listeners = FakeAudioListeners(queue: queue)
                state.withLock { $0.made.append(listeners) }
                return listeners
            },
            after: { [self] queue, delay, work in
                if realDelay {
                    queue.asyncAfter(deadline: .now() + delay, execute: work)
                } else {
                    state.withLock { $0.scheduled.append((queue, work)) }
                }
            })
    }

    /// Runs the coalesced reads that are due, on the probe's queue.
    func runScheduled() {
        let due = state.withLock { s in
            defer { s.scheduled = [] }
            return s.scheduled
        }
        for (queue, work) in due { queue.sync(execute: work) }
    }
}

/// Counts what the probe emitted.
final class Emits: Sendable {
    private let value = Mutex<[[MetricReading]]>([])
    var batches: [[MetricReading]] { value.withLock { $0 } }
    var emit: @Sendable ([MetricReading]) -> Void { { [self] readings in value.withLock { $0.append(readings) } } }
}

@Suite struct AudioListenerLifecycleTests {
    /// Installing and removing the listeners repeatedly neither crashes nor leaves the probe
    /// unable to start again. Fakes only: no real CoreAudio listener is installed (TC-10).
    @Test func startStopRepeatedly() {
        let audio = FakeAudio()
        let probe = AudioProbe(backend: audio.backend)
        for round in 1...3 {
            probe.startEvents { _ in }
            #expect(audio.system.count == 4)
            #expect(audio.devices.count > 0)
            #expect(probe.registrationCount == round)
            probe.stopEvents()
            #expect(audio.system.count == 0)
            #expect(audio.devices.count == 0)
        }
        probe.stopEvents()   // stop without start is harmless
    }

    /// CE-4: an app starting audio fires several listeners (the process list, the new process,
    /// the device running). They are read once, with one re-registration.
    @Test func aBurstOfChangesIsReadOnceWithOneReRegistration() {
        let audio = FakeAudio()
        let probe = AudioProbe(backend: audio.backend)
        let emits = Emits()
        probe.startEvents(emits.emit)
        #expect(probe.registrationCount == 1)
        audio.topology.processes = [100, 101]                       // a new process object
        audio.system.fire(kAudioHardwarePropertyProcessObjectList)
        audio.devices.fire(kAudioProcessPropertyIsRunningOutput)
        audio.devices.fire(kAudioDevicePropertyDeviceIsRunningSomewhere)
        audio.devices.fire(kAudioDevicePropertyNominalSampleRate)
        audio.system.fire(kAudioHardwarePropertyProcessObjectList)
        #expect(audio.scheduledCount == 1)                          // one read for the whole burst
        #expect(audio.samples == 0)
        audio.runScheduled()
        #expect(probe.registrationCount == 2)                       // re-registered once
        #expect(audio.samples == 1)
        #expect(emits.batches.count == 1)
        probe.stopEvents()
    }

    @Test func aRunningChangeReadsWithoutReRegistering() {
        let audio = FakeAudio()
        let probe = AudioProbe(backend: audio.backend)
        probe.startEvents { _ in }
        audio.devices.fire(kAudioDevicePropertyDeviceIsRunningSomewhere)
        audio.devices.fire(kAudioProcessPropertyIsRunningInput)
        audio.runScheduled()
        #expect(audio.activityReads == 1)                         // who is running: no full sample
        #expect(audio.samples == 0)
        #expect(probe.registrationCount == 1)
        // The device list changed but every watched object is the same: no re-registration.
        audio.system.fire(kAudioHardwarePropertyDevices)
        audio.runScheduled()
        #expect(audio.samples == 1)
        #expect(probe.registrationCount == 1)
        // A new default output device: re-registered on it.
        audio.topology.output = 11
        audio.system.fire(kAudioHardwarePropertyDefaultOutputDevice)
        audio.runScheduled()
        #expect(probe.registrationCount == 2)
        probe.stopEvents()
    }

    /// A default device that gains input streams gets its "running" listener, so "microphone
    /// in use" follows it.
    @Test func aDefaultDeviceGainingAnInputIsWatched() {
        let audio = FakeAudio()
        let probe = AudioProbe(backend: audio.backend)
        probe.startEvents { _ in }
        audio.topology.inputDevices = [20, 10]
        audio.devices.fire(kAudioDevicePropertyStreams)
        audio.runScheduled()
        #expect(probe.registrationCount == 2)
        #expect(audio.samples == 1)
        probe.stopEvents()
    }

    /// The volume keys stay instant: a level change is read at once, never collected.
    @Test func aVolumeChangeIsReadAtOnce() {
        let audio = FakeAudio()
        let probe = AudioProbe(backend: audio.backend)
        let emits = Emits()
        probe.startEvents(emits.emit)
        audio.devices.fire(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        #expect(audio.levelReads > 0)
        #expect(emits.batches.count == audio.levelReads)
        #expect(audio.scheduledCount == 0)
        #expect(audio.samples == 0)
        #expect(probe.registrationCount == 1)
        probe.stopEvents()
    }

    /// Finding 4: an app starting a sound adds the two listeners of its process object and
    /// nothing else; nothing is removed, and only the activity is read.
    @Test func aNewProcessAddsOnlyItsTwoListeners() {
        let audio = FakeAudio()
        let probe = AudioProbe(backend: audio.backend)
        probe.startEvents { _ in }
        let adds = audio.devices.adds
        #expect(adds == 2 * AudioProbe.deviceSelectors.count + 1 + 2)   // two default devices, one mic, one process
        audio.topology.processes = [100, 101]
        audio.system.fire(kAudioHardwarePropertyProcessObjectList)
        audio.runScheduled()
        #expect(audio.devices.adds == adds + 2)
        #expect(audio.devices.removals == 0)
        #expect(audio.devices.keys.contains(.process(101)))
        #expect(audio.activityReads == 1)
        #expect(audio.samples == 0)
        probe.stopEvents()
    }

    @Test func aProcessThatQuitLosesOnlyItsListeners() {
        let audio = FakeAudio()
        audio.topology.processes = [100, 101]
        let probe = AudioProbe(backend: audio.backend)
        probe.startEvents { _ in }
        let adds = audio.devices.adds
        audio.topology.processes = [100]
        audio.system.fire(kAudioHardwarePropertyProcessObjectList)
        audio.runScheduled()
        #expect(audio.devices.removals == 2)
        #expect(audio.devices.adds == adds)
        #expect(!audio.devices.keys.contains(.process(101)))
        #expect(audio.devices.keys.contains(.process(100)))
        probe.stopEvents()
    }

    /// A new default output moves only that device's listeners; the input, the mic and the
    /// processes keep theirs.
    @Test func aNewDefaultOutputMovesOnlyItsListeners() {
        let audio = FakeAudio()
        let probe = AudioProbe(backend: audio.backend)
        probe.startEvents { _ in }
        let adds = audio.devices.adds
        audio.topology.output = 11
        audio.system.fire(kAudioHardwarePropertyDefaultOutputDevice)
        audio.runScheduled()
        #expect(audio.devices.removals == AudioProbe.deviceSelectors.count)
        #expect(audio.devices.adds == adds + AudioProbe.deviceSelectors.count)
        #expect(audio.devices.keys == [.device(11), .device(20), .running(20), .process(100)])
        #expect(audio.samples == 1)                                // a device changed: the full read
        probe.stopEvents()
    }

    /// A headset that is both the default output and input is watched once, not twice.
    @Test func oneDeviceForOutputAndInputIsWatchedOnce() {
        let audio = FakeAudio()
        audio.topology = AudioProbe.Topology(output: 30, input: 30, inputDevices: [30], processes: [])
        let probe = AudioProbe(backend: audio.backend)
        probe.startEvents { _ in }
        #expect(audio.devices.count == AudioProbe.deviceSelectors.count + 1)
        probe.stopEvents()
    }

    @Test func aReadDueAfterStopNeverRuns() {
        let audio = FakeAudio()
        let probe = AudioProbe(backend: audio.backend)
        let emits = Emits()
        probe.startEvents(emits.emit)
        audio.devices.fire(kAudioDevicePropertyDeviceIsRunningSomewhere)
        probe.stopEvents()
        audio.runScheduled()
        #expect(audio.samples == 0)
        #expect(emits.batches.isEmpty)
    }
}
