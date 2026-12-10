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
        let handler: @Sendable () -> Void
    }

    let queue: DispatchQueue
    /// Touched on `queue` only (the probe calls in from there; the test goes through `queue.sync`).
    private var entries: [Entry] = []
    private var removals = 0

    init(queue: DispatchQueue) { self.queue = queue }

    func add(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope, handler: @escaping @Sendable () -> Void) {
        entries.append(Entry(object: object, selector: selector, handler: handler))
    }

    func removeAll() {
        removals += 1
        entries.removeAll()
    }

    var count: Int { queue.sync { entries.count } }

    /// Fires every listener on `selector` on the probe's queue, as CoreAudio does.
    func fire(_ selector: AudioObjectPropertySelector) {
        let handlers = queue.sync { entries.filter { $0.selector == selector }.map(\.handler) }
        for handler in handlers { queue.sync { handler() } }
    }
}

/// A fake CoreAudio for `AudioProbe.Backend`: no device is read, no listener is installed, and
/// the coalescing delay runs only when the test says so.
final class FakeAudio: @unchecked Sendable {
    private let state = Mutex(State())
    struct State {
        var topology = AudioProbe.Topology(output: 10, input: 20, inputDevices: [20], processes: [100])
        var samples = 0
        var levelReads = 0
        var made: [FakeAudioListeners] = []
        var scheduled: [(DispatchQueue, @Sendable () -> Void)] = []
    }

    var topology: AudioProbe.Topology {
        get { state.withLock { $0.topology } }
        set { state.withLock { $0.topology = newValue } }
    }
    var samples: Int { state.withLock { $0.samples } }
    var levelReads: Int { state.withLock { $0.levelReads } }
    var scheduledCount: Int { state.withLock { $0.scheduled.count } }
    /// The first listener set made is the system one, the second the per-device one.
    var system: FakeAudioListeners { state.withLock { $0.made[0] } }
    var devices: FakeAudioListeners { state.withLock { $0.made[1] } }

    var backend: AudioProbe.Backend {
        AudioProbe.Backend(
            sample: { [self] in
                state.withLock { $0.samples += 1 }
                return [.text("audio.output.device", "Speakers")]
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
            after: { [self] queue, _, work in state.withLock { $0.scheduled.append((queue, work)) } })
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
        #expect(audio.samples == 1)
        #expect(probe.registrationCount == 1)
        // The device list changed but every watched object is the same: no re-registration.
        audio.system.fire(kAudioHardwarePropertyDevices)
        audio.runScheduled()
        #expect(audio.samples == 2)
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
