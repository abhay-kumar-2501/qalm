import AppKit
import CryptoKit
import Foundation
import Synchronization
import SwiftUI
import Testing
@testable import QalmIsland

/// Final audit B: reads and helpers off the main thread, a safe AX observer, the helper's lifecycle.
/// Event-driven throughout: nothing here sleeps or waits on a clock.

/// Records what happened and whether each call was on the main thread.
private final class CallLog: Sendable {
    private let entries = Mutex<[(name: String, onMain: Bool)]>([])
    func add(_ name: String) { entries.withLock { $0.append((name, Thread.isMainThread)) } }
    var names: [String] { entries.withLock { $0.map(\.name) } }
    var anyOnMain: Bool { entries.withLock { $0.contains { $0.onMain } } }
}

/// A background that only runs what the test lets it, in order.
private final class ManualBackground: Sendable {
    private let queued = Mutex<[@Sendable () -> Void]>([])
    var background: IslandBackground { IslandBackground { [self] work in queued.withLock { $0.append(work) } } }
    var count: Int { queued.withLock { $0.count } }
    func runAll() {
        while let next = queued.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { next() }
    }
}

/// Waits until everything queued on `background` so far has run.
private func barrier(_ background: IslandBackground) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        background.perform { continuation.resume() }
    }
}

// MARK: - 1. The Core Audio listener is added and removed off the main thread

@Suite struct IslandAudioListenerTests {
    private func registrar(_ log: CallLog) -> IslandAudioRestartRegistrar {
        IslandAudioRestartRegistrar(add: { _ in log.add("add") }, remove: { log.add("remove") })
    }

    @MainActor @Test func startAndStopQueueTheCallsAndNeverRunThemOnMain() async {
        let log = CallLog()
        let background = IslandBackground.serial("test.audio-listener")
        let listener = IslandAudioRestartListener(registrar: registrar(log), background: background, onRestart: {})
        listener.start()
        listener.stop()                                        // right behind the add, as a quick hide would
        await barrier(background)
        #expect(log.names == ["add", "remove"])                // in order, so nothing is left registered
        #expect(!log.anyOnMain)
    }

    @MainActor @Test func creatingTheListenerIsCheapAndMakesNoCoreAudioCallOnTheCaller() {
        let log = CallLog()
        let manual = ManualBackground()
        let listener = IslandAudioRestartListener(registrar: registrar(log), background: manual.background, onRestart: {})
        listener.start()
        #expect(log.names.isEmpty && manual.count == 1)        // queued, not made, on the caller's thread
        manual.runAll()
        #expect(log.names == ["add"])
    }

    @MainActor @Test func aStopThatRacesAnAddInFlightRemovesExactlyOnce() {
        let log = CallLog()
        let manual = ManualBackground()
        let listener = IslandAudioRestartListener(registrar: registrar(log), background: manual.background, onRestart: {})
        listener.start()
        listener.stop()                                        // the deinit arrives before the add ran
        listener.stop()                                        // and a second stop changes nothing
        manual.runAll()
        #expect(log.names == ["add", "remove"])                // the queued add ran first, the remove undid it, once
    }

    @MainActor @Test func aStopAfterTheAddRemovesItOnceAndANewStartAfterStopDoesNothing() {
        let log = CallLog()
        let manual = ManualBackground()
        let listener = IslandAudioRestartListener(registrar: registrar(log), background: manual.background, onRestart: {})
        listener.start()
        manual.runAll()
        listener.stop()
        listener.stop()
        manual.runAll()
        listener.start()
        manual.runAll()
        #expect(log.names == ["add", "remove"])
    }

    @MainActor @Test func theRestartHandlerReachesTheOwner() {
        let handled = Mutex<(handler: (@Sendable () -> Void)?, calls: Int)>((nil, 0))
        let registrar = IslandAudioRestartRegistrar(add: { handler in handled.withLock { $0.handler = handler } }, remove: {})
        let manual = ManualBackground()
        let listener = IslandAudioRestartListener(registrar: registrar, background: manual.background) {
            handled.withLock { $0.calls += 1 }
        }
        listener.start()
        manual.runAll()
        handled.withLock { $0.handler }?()
        #expect(handled.withLock { $0.calls } == 1)
    }
}

// MARK: - 2. Path icons come from the off-main lookup

@MainActor @Suite struct IslandPathIconTests {
    private let path = "/Applications/Meetly.app"

    private func identity(path: String?, bundleID: String? = "test.meetly") -> IslandAppIdentity {
        IslandAppIdentity(key: bundleID ?? path ?? "k", bundleID: bundleID, bundlePath: path, name: "Meetly")
    }

    // No suspension point in this test: the icon cache and its runner are process-wide, so another
    // suite must never run between the stubs going in and coming out.
    @Test func aPathBasedAppNeverResolvesOnMainAndShowsThePlaceholderUntilItArrives() {
        let original = IslandAppIcon.resolver, originalRunner = IslandAppIcon.runner
        defer {
            IslandAppIcon.resolver = original
            IslandAppIcon.runner = originalRunner
            IslandAppIcon.reset()
            IslandAppPresence.set(nil, for: "test.path.icon")
        }
        IslandAppIcon.reset()
        let log = CallLog()
        let keys = Mutex<[String]>([])
        IslandAppIcon.resolver = { key in
            log.add("resolve")
            keys.withLock { $0.append(key) }
            return .init(image: NSImage(size: NSSize(width: 4, height: 4)))
        }
        var queued: [() -> Void] = []
        IslandAppIcon.runner = { work, done in
            queued.append {
                nonisolated(unsafe) var result: IslandAppIcon.Resolved?
                let lookup = DispatchQueue(label: "test.icon-lookup"), finished = DispatchSemaphore(value: 0)
                lookup.async { result = work(); finished.signal() }          // off the main thread, then back
                finished.wait()
                done(result!)
            }
        }
        IslandAppPresence.set(identity(path: path), for: "test.path.icon")
        // Set prefetched the path, and nothing resolved yet: the body only reads the cache.
        #expect(IslandAppPresence.iconState(forActivityID: "test.path.icon")?.isLoading == true)
        #expect(IslandAppPresence.icon(forActivityID: "test.path.icon") == nil)
        #expect(log.names.isEmpty && queued.count == 1)                       // one lookup, not one per redraw
        queued.removeFirst()()
        #expect(IslandAppPresence.icon(forActivityID: "test.path.icon") != nil)   // published on arrival
        #expect(keys.withLock { $0 } == [path])                               // cache key = path
        #expect(log.names == ["resolve"] && !log.anyOnMain)
        #expect(queued.isEmpty)                                               // reading again does not look up again
    }

    @Test func browsingManyAppsKeepsTheIconOfTheAppOnScreen() {
        let original = IslandAppIcon.resolver, originalRunner = IslandAppIcon.runner
        defer {
            IslandAppIcon.resolver = original
            IslandAppIcon.runner = originalRunner
            IslandAppIcon.reset()
            IslandAppPresence.set(nil, for: "test.pin.mic")
        }
        IslandAppIcon.reset()
        IslandAppIcon.resolver = { _ in .init(image: NSImage(size: NSSize(width: 4, height: 4))) }
        IslandAppIcon.runner = { work, done in done(work()) }
        IslandAppPresence.set(identity(path: path), for: "test.pin.mic")        // a mic app, shown
        #expect(IslandAppPresence.icon(forActivityID: "test.pin.mic") != nil)
        for n in 0..<12 { IslandAppIcon.prefetch("browse.app.\(n)") }           // switching through 12 other apps
        for n in 0..<IslandAppIcon.capacity { IslandAppIcon.prefetch("more.app.\(n)") }
        #expect(IslandAppPresence.icon(forActivityID: "test.pin.mic") != nil)   // still cached: never evicted while shown
        #expect(IslandAppIcon.cachedCount <= IslandAppIcon.capacity)
    }

    @Test func thePlaceholderFrameEqualsTheIconFrame() {
        for size in [IslandConstants.wingFontSize, 11, 15] {
            let side = IslandSymbolView.side(size)
            let placeholder = NSHostingView(rootView: IslandIconPlaceholder(side: side)).fittingSize
            let icon = NSHostingView(rootView: IslandAppIconImage(icon: NSImage(size: NSSize(width: 64, height: 40)), side: side))
                .fittingSize
            #expect(placeholder == CGSize(width: side, height: side))
            #expect(icon == placeholder)
        }
    }

    @Test func anAppWithoutAPathStillUsesItsBundleIDAndASystemProcessHasNoIcon() {
        let original = IslandAppIcon.runner
        defer { IslandAppIcon.runner = original; IslandAppIcon.reset(); IslandAppPresence.set(nil, for: "test.id.icon") }
        IslandAppIcon.reset()
        IslandAppIcon.runner = { _, _ in }                                    // never completes: only the keys matter
        IslandAppPresence.set(identity(path: nil, bundleID: "test.byid"), for: "test.id.icon")
        #expect(IslandAppPresence.iconState(forActivityID: "test.id.icon")?.isLoading == true)
        IslandAppPresence.set(.system, for: "test.id.icon")
        #expect(IslandAppPresence.iconState(forActivityID: "test.id.icon") == nil)
    }
}

// MARK: - 3. The AX observer's refcon outlives every callback

@Suite struct IslandAppWindowWatchTests {
    @Test func aCallbackAfterStopDoesNothing() {
        let changes = Mutex(0)
        let refcon = AppWindowWatchRefcon { changes.withLock { $0 += 1 } }
        let raw = Unmanaged.passRetained(refcon).toOpaque()
        defer { Unmanaged<AppWindowWatchRefcon>.fromOpaque(raw).release() }
        AppWindowWatchRefcon.fire(refcon: raw)
        #expect(changes.withLock { $0 } == 1)
        refcon.stop()
        AppWindowWatchRefcon.fire(refcon: raw)                                // already on its way when stop ran
        AppWindowWatchRefcon.fire(refcon: nil)
        #expect(changes.withLock { $0 } == 1)
    }

    @Test func theBoxIsReleasedOnlyAfterTheSourceIsRemovedOnMain() {
        weak var weakBox: AppWindowWatchRefcon?
        let order = CallLog()
        let alive = Mutex<[Bool]>([])
        var onMain: [@Sendable () -> Void] = []
        var raw: UnsafeMutableRawPointer?
        do {
            let box = AppWindowWatchRefcon {}
            weakBox = box
            raw = Unmanaged.passRetained(box).toOpaque()
        }
        let pointer = raw!
        AppWindowWatchRefcon.teardown(pointer, removeSource: {
            order.add("remove")
            alive.withLock { $0.append(true) }                                // still retained while the source goes
        }, onMain: { onMain.append($0) })
        #expect(order.names.isEmpty && weakBox != nil)                        // nothing happens off main, and nothing is freed early
        onMain.removeFirst()()
        #expect(order.names == ["remove"] && alive.withLock { $0 } == [true])
        #expect(weakBox == nil)                                               // released after the removal
    }
}

// MARK: - 4. AX reads keep only the newest waiting request

@Suite struct IslandLatestReadLaneTests {
    @MainActor @Test func fiveRequestsWhileOneHangsEndInTwoReadsAndTheNewestWins() async {
        let background = IslandBackground.serial("test.ax-lane")
        let lane = IslandLatestReadLane<Int32>(background: background, deliver: { work in Task { @MainActor in work() } })
        let reads = CallLog()
        let readPIDs = Mutex<[Int32]>([])
        let hang = DispatchSemaphore(value: 0)
        let outcomes = Mutex<[Int32: String]>([:])
        await withCheckedContinuation { (finished: CheckedContinuation<Void, Never>) in
            for pid in Int32(1)...5 {
                lane.submit({
                    reads.add("read")
                    readPIDs.withLock { $0.append(pid) }
                    if pid == 1 { hang.wait() }                                  // the first read hangs until released
                    return pid
                }, completion: { outcome in
                    switch outcome {
                    case .value(let value): outcomes.withLock { $0[pid] = "value \(value)" }
                    case .superseded: outcomes.withLock { $0[pid] = "superseded" }
                    }
                    if pid == 5 { finished.resume() }
                })
            }
            hang.signal()
        }
        await barrier(background)
        #expect(readPIDs.withLock { $0 } == [1, 5])                              // exactly two reads: in flight + the newest
        #expect(reads.names.count == 2 && !reads.anyOnMain)
        #expect(outcomes.withLock { $0 } == [1: "value 1", 2: "superseded", 3: "superseded", 4: "superseded", 5: "value 5"])
    }

    @MainActor @Test func aLaterRequestAfterTheLaneIsIdleRunsAtOnce() async {
        let background = IslandBackground.serial("test.ax-lane-idle")
        let lane = IslandLatestReadLane<Int>(background: background, deliver: { work in Task { @MainActor in work() } })
        for value in 1...2 {
            let got = await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
                lane.submit({ value }, completion: { outcome in
                    if case .value(let v) = outcome { continuation.resume(returning: v) } else { continuation.resume(returning: nil) }
                })
            }
            #expect(got == value)
        }
    }
}

// MARK: - 5. The music helper tries again (see IslandNowPlayingAnySourceTests for the feed's cool-down tests)

// MARK: - 6. The helper ends with qalm

@Suite struct IslandAdapterWatchdogTests {
    private static let paths = IslandAdapterPaths(
        app: URL(fileURLWithPath: "/Applications/x.app"),
        script: URL(fileURLWithPath: "/Applications/x.app/Contents/Resources/s.pl"),
        framework: URL(fileURLWithPath: "/Applications/x.app/Contents/Frameworks/F.framework"))

    @Test func theStreamRunsUnderTheWrapperWithTheSameAdapterCommandAndTheSameEnvironment() throws {
        let pipe = Pipe()
        let process = Self.paths.process(IslandAdapterPaths.streamArguments, lifeline: pipe.fileHandleForReading)
        #expect(process.executableURL?.path == "/usr/bin/perl")
        #expect(process.arguments == ["-e", IslandAdapterPaths.watchdogSource, "--",
                                      "/Applications/x.app/Contents/Resources/s.pl",
                                      "/Applications/x.app/Contents/Frameworks/F.framework",
                                      "stream", "--debounce=100", "--micros"])
        #expect(process.environment == ["PATH": "/usr/bin:/bin"])
        #expect(process.currentDirectoryURL?.path == "/")
        #expect((process.standardInput as? FileHandle)?.fileDescriptor == pipe.fileHandleForReading.fileDescriptor)
        // What the wrapper finally runs is the plain adapter command (what the orphan check recognizes).
        #expect(IslandAdapterPaths.watchdogSource.contains("exec { '/usr/bin/perl' } '/usr/bin/perl', @ARGV;"))
        // Without a lifeline (sends) nothing changes: no wrapper, stdin is /dev/null.
        let plain = Self.paths.process(["send", "1"])
        #expect(plain.arguments == ["/Applications/x.app/Contents/Resources/s.pl",
                                    "/Applications/x.app/Contents/Frameworks/F.framework", "send", "1"])
        #expect((plain.standardInput as? FileHandle)?.fileDescriptor == FileHandle.nullDevice.fileDescriptor)
    }

    @Test func theVendoredAdapterIsUntouched() throws {
        var root = URL(fileURLWithPath: #filePath)
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path), root.path != "/" {
            root.deleteLastPathComponent()
        }
        let script = root.appendingPathComponent("vendor/mediaremote-adapter/bin/mediaremote-adapter.pl")
        let digest = SHA256.hash(data: try Data(contentsOf: script)).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "6faa65741e884cf01ee327cf494cfdf280fd148fea3e2b62232f3170ed369307")
    }

    /// A real perl, headless: the wrapper runs a dummy "adapter" that waits forever; closing the
    /// write end of its stdin (what the kernel does when qalm dies, `kill -9` included) must end it.
    @Test(.timeLimit(.minutes(1))) func theWrappedHelperEndsWhenItsParentGoesAway() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-watchdog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dummy = dir.appendingPathComponent("dummy.pl")
        // Says it is running, then blocks until a signal arrives.
        try "$| = 1; print \"ready\\n\"; select(undef, undef, undef, 600);\n".write(to: dummy, atomically: true, encoding: .utf8)
        let paths = IslandAdapterPaths(app: dir, script: dummy, framework: dir)
        let lifeline = Pipe()
        let process = paths.process([], lifeline: lifeline.fileHandleForReading)
        let output = Pipe()
        process.standardOutput = output
        let ready = AsyncStream<Void>.makeStream()
        output.fileHandleForReading.readabilityHandler = { handle in
            if !handle.availableData.isEmpty { ready.continuation.yield() }
        }
        let ended = AsyncStream<Process>.makeStream()
        process.terminationHandler = { ended.continuation.yield($0) }
        try process.run()
        try? lifeline.fileHandleForReading.close()
        var iterator = ready.stream.makeAsyncIterator()
        await iterator.next()                                                 // the dummy is up (no clock)
        try lifeline.fileHandleForWriting.close()                             // the parent "dies"
        var done = ended.stream.makeAsyncIterator()
        let result = await done.next()
        output.fileHandleForReading.readabilityHandler = nil
        #expect(result?.terminationReason == .uncaughtSignal && result?.terminationStatus == SIGTERM)
    }

    /// While the parent lives the helper stays up, and ending it normally still works.
    @Test(.timeLimit(.minutes(1))) func theWrappedHelperKeepsRunningWhileTheParentLivesAndEndsOnSIGTERM() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qalm-watchdog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dummy = dir.appendingPathComponent("dummy.pl")
        try "$| = 1; print \"ready\\n\"; select(undef, undef, undef, 600);\n".write(to: dummy, atomically: true, encoding: .utf8)
        let paths = IslandAdapterPaths(app: dir, script: dummy, framework: dir)
        let lifeline = Pipe()
        let process = paths.process([], lifeline: lifeline.fileHandleForReading)
        let output = Pipe()
        process.standardOutput = output
        let ready = AsyncStream<Void>.makeStream()
        output.fileHandleForReading.readabilityHandler = { handle in
            if !handle.availableData.isEmpty { ready.continuation.yield() }
        }
        let ended = AsyncStream<Process>.makeStream()
        process.terminationHandler = { ended.continuation.yield($0) }
        try process.run()
        try? lifeline.fileHandleForReading.close()
        var iterator = ready.stream.makeAsyncIterator()
        await iterator.next()                                                 // up, with the lifeline still open
        process.terminate()
        var done = ended.stream.makeAsyncIterator()
        let result = await done.next()
        output.fileHandleForReading.readabilityHandler = nil
        #expect(result?.terminationStatus == SIGTERM)
        try? lifeline.fileHandleForWriting.close()
    }
}
