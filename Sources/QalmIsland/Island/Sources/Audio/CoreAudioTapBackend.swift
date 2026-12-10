import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import QalmCore

/// The real tap backend: public Core Audio process-tap API (macOS 14.2+), no private API.
///
/// - The tap is a stereo mixdown of the player's processes, private to qalm and non-muting
///   (`CATapMuteBehavior.unmuted`): what the user hears never changes.
/// - It sits in a private aggregate device clocked by the default output device; the IOProc reads
///   the tap's input buffers in place and only reduces them to RMS and peak (`AudioLevelSink`).
///   The output buffers are left untouched (silence), so nothing is added to what plays.
/// - `processes(for:)` and `startTap(processes:)` run on the meter's worker queue, never on the
///   main thread: creating a tap and an aggregate device can block while coreaudiod is busy.
/// - Not exercised in CI: the tests drive `AudioLevelMeter` through a fake backend.
final class CoreAudioTapBackend: AudioTapBackend {
    init() {}

    func processes(for target: AudioPlayerTarget) -> [AudioObjectID] {
        let all = CoreAudioProperty.objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        return all.filter { process in
            if let pid = target.pid, CoreAudioProperty.value(process, kAudioProcessPropertyPID, pid_t(0)) == pid {
                return true
            }
            guard let bundleID = CoreAudioProperty.string(process, kAudioProcessPropertyBundleID), !bundleID.isEmpty else {
                return false
            }
            return bundleID == target.bundleID || IslandMediaSource.owningApp(bundleID) == target.bundleID
        }
    }

    func startTap(processes: [AudioObjectID]) throws -> any AudioTapSession {
        let session = CoreAudioTapSession()
        do {
            try session.start(processes: processes)
        } catch {
            session.stop()
            throw error
        }
        return session
    }

    func runningOutput(_ processes: [AudioObjectID]) -> Set<AudioObjectID> {
        Set(processes.filter { CoreAudioProperty.value($0, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0 != 0 })
    }

    @MainActor func observeSystem(on worker: AudioTapWorker,
                                  _ handler: @escaping @MainActor @Sendable (AudioSystemEvent) -> Void) -> ObservationToken {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        var workspaceTokens: [NSObjectProtocol] = []
        var distributedTokens: [NSObjectProtocol] = []
        let workspaceEvents: [(Notification.Name, AudioSystemEvent)] = [
            (NSWorkspace.willSleepNotification, .willSleep), (NSWorkspace.didWakeNotification, .didWake),
            (NSWorkspace.screensDidSleepNotification, .screensDidSleep),
            (NSWorkspace.screensDidWakeNotification, .screensDidWake),
        ]
        for (name, event) in workspaceEvents {
            workspaceTokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler(event) }
            })
        }
        let lockEvents: [(String, AudioSystemEvent)] = [
            ("com.apple.screenIsLocked", .screenLocked), ("com.apple.screenIsUnlocked", .screenUnlocked),
            (PowerState.screenSaverDidStart, .screenSaverStarted), (PowerState.screenSaverDidStop, .screenSaverStopped),
        ]
        for (name, event) in lockEvents {
            distributedTokens.append(distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler(event) }
            })
        }
        // Adding and removing a Core Audio listener is a call into coreaudiod: on the worker
        // queue, in order (a remove never overtakes its add). The blocks are delivered on main.
        let listeners = CoreAudioListeners()
        worker.run {
            listeners.add(kAudioHardwarePropertyDefaultOutputDevice) { handler(.defaultOutputChanged) }
            listeners.add(kAudioHardwarePropertyProcessObjectList) { handler(.processesChanged) }
        }
        nonisolated(unsafe) let unsafeWorkspaceTokens = workspaceTokens
        nonisolated(unsafe) let unsafeDistributedTokens = distributedTokens
        return ObservationToken {
            worker.run { listeners.removeAll() }
            performOnMain {
                unsafeWorkspaceTokens.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
                unsafeDistributedTokens.forEach { DistributedNotificationCenter.default().removeObserver($0) }
            }
        }
    }
}

/// One tap, its aggregate device and its IOProc. Built step by step; `stop()` undoes whatever
/// was built, in reverse.
///
/// Confined to the meter's serial worker queue: `start` and `stop` run only there, in order, so
/// the mutable IDs are never touched from two threads. The main actor only reads `sink`, which is
/// set before the session is handed over and never changes after.
final class CoreAudioTapSession: AudioTapSession, @unchecked Sendable {
    private(set) var sink = AudioLevelSink(sampleRate: 48_000)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var retainedSink: Unmanaged<AudioLevelSink>?
    private var started = false
    private var stopped = false

    /// The private aggregate device's UID prefix. QalmSensors' `AudioProbe.ownLevelMeterUIDPrefix`
    /// must match it, so the tap's input never reads as "microphone in use".
    nonisolated static let aggregateUIDPrefix = "dev.qalm.levelmeter."

    func start(processes: [AudioObjectID]) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "qalm level meter"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tapID))

        guard let format = CoreAudioProperty.value(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription()),
              format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32, format.mSampleRate > 0 else {
            throw AudioTapError(.unsupportedFormat)
        }
        sink = AudioLevelSink(sampleRate: format.mSampleRate)

        let outputID = CoreAudioProperty.value(AudioObjectID(kAudioObjectSystemObject),
                                               kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(kAudioObjectUnknown))
        guard let outputID, outputID != kAudioObjectUnknown,
              let outputUID = CoreAudioProperty.string(outputID, kAudioDevicePropertyDeviceUID) else {
            throw AudioTapError(.coreAudio(kAudioHardwareBadDeviceError))
        }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "qalm level meter",
            kAudioAggregateDeviceUIDKey: Self.aggregateUIDPrefix + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID))

        let retained = Unmanaged.passRetained(sink)
        retainedSink = retained
        try check(AudioDeviceCreateIOProcID(aggregateID, AudioLevelIOProc.proc, retained.toOpaque(), &procID))
        try check(AudioDeviceStart(aggregateID, procID))
        started = true
    }

    /// Tears the tap down, synchronously, on the meter's worker queue (off the main thread:
    /// stopping IO and destroying the aggregate device can block for tens of milliseconds). The
    /// order is fixed: stop, destroy the IOProc, the aggregate, the tap, then release the sink.
    /// A tap made after this is a new tap and a new aggregate device with their own IDs.
    func stop() {
        guard !stopped else { return }
        stopped = true
        if let procID {
            if started { AudioDeviceStop(aggregateID, procID) }
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        // Only after IO stopped: the callback no longer touches the sink.
        retainedSink?.release()
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        retainedSink = nil
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw AudioTapError(.coreAudio(status)) }
    }
}

/// The IOProc, outside any actor: it runs on Core Audio's realtime thread. It reduces the tap's
/// input buffers in place to levels and returns; no allocation, lock, retain or Objective-C.
enum AudioLevelIOProc {
    static var proc: AudioDeviceIOProc {
        { _, _, input, _, _, _, clientData in
            guard let clientData else { return noErr }
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            Unmanaged<AudioLevelSink>.fromOpaque(clientData)._withUnsafeGuaranteedRef { $0.ingest(buffers) }
            return noErr
        }
    }
}

/// Core Audio property listeners on the system object, delivered on the main queue. Added and
/// removed only on the meter's serial worker queue, so the list is never touched from two threads.
private final class CoreAudioListeners: @unchecked Sendable {
    private var listeners: [(selector: AudioObjectPropertySelector, block: AudioObjectPropertyListenerBlock)] = []

    func add(_ selector: AudioObjectPropertySelector, _ onChange: @escaping @MainActor @Sendable () -> Void) {
        let block: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { onChange() } }
        var address = CoreAudioProperty.address(selector)
        guard AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block) == noErr
        else { return }
        listeners.append((selector, block))
    }

    func removeAll() {
        for listener in listeners {
            var address = CoreAudioProperty.address(listener.selector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener.block)
        }
        listeners = []
    }
}

/// Read-only Core Audio property helpers (global scope, main element).
enum CoreAudioProperty {
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var value = initial
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &ref) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        guard status == noErr, let ref else { return nil }
        return ref.takeRetainedValue() as String
    }
}
