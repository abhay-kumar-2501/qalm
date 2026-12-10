import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// How long one piece of main-thread work held the main thread.
struct MainThreadHold: CustomStringConvertible {
    /// Wall-clock time: what a user would feel, but inflated when a loaded machine preempts us.
    var wall: Duration
    /// The main thread's own CPU time: immune to preemption, blind to blocking waits.
    var cpu: Duration

    /// A hang: 100 ms or more of the main thread's own work, or a second or more of wall time (a
    /// blocking wait). Neither bound trips on a loaded CI runner; a blocking Core Audio call on
    /// main is also caught exactly by the fake's `mainThreadCalls`.
    var isHang: Bool { cpu >= MainThreadWatchdog.limit || wall >= MainThreadWatchdog.wallLimit }

    var description: String { "\(wall) wall, \(cpu) CPU" }
}

/// Measures how long the main thread is held while a scenario runs.
///
/// - Every piece of main-thread work the scenario causes is timed: each step the test runs
///   (`step`), and each tap result the meter's worker hands back to main (`worker(on:)`). With
///   fakes for everything else (manual scheduler and ticker), that is all of it. Each is timed in
///   the main thread's CPU time (limit 100 ms, so a loaded runner that preempts us cannot fail
///   it) and in wall time (limit 1 s, which catches a blocking wait).
/// - A main-queue heartbeat (every 5 ms) runs alongside, and the test waits for a beat between
///   steps, so main must be free between them. Its largest gap is reported, not asserted: Swift
///   Testing runs other suites' main-actor tests in the same process while this one awaits, and
///   their work lands in the gap too.
@MainActor final class MainThreadWatchdog {
    nonisolated static let limit: Duration = .milliseconds(100)
    nonisolated static let wallLimit: Duration = .seconds(1)

    private(set) var longest = MainThreadHold(wall: .zero, cpu: .zero)
    private(set) var hangs: [String] = []
    private(set) var largestGap: Duration = .zero
    private(set) var beats = 0
    private var lastBeat = ContinuousClock.now
    private var timer: DispatchSourceTimer?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func start() {
        lastBeat = .now
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.beat() } }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }

    private func beat() {
        let now = ContinuousClock.now
        largestGap = max(largestGap, now - lastBeat)
        lastBeat = now
        beats += 1
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume() }
    }

    /// Waits for the next heartbeat: the main queue was free to run it.
    func nextBeat() async {
        guard timer != nil else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Runs `body` on the calling (main) thread and measures how long it held it.
    static func measure(_ body: () -> Void) -> MainThreadHold {
        let wallStart = ContinuousClock.now
        let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        body()
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) &- cpuStart
        return MainThreadHold(wall: ContinuousClock.now - wallStart, cpu: .nanoseconds(Int64(cpu)))
    }

    /// Runs `body` on main and times it.
    func step(_ name: String, _ body: () -> Void) {
        record(Self.measure(body), name)
    }

    func record(_ hold: MainThreadHold, _ name: String) {
        if hold.isHang { hangs.append("\(name): \(hold)") }
        longest = MainThreadHold(wall: max(hold.wall, longest.wall), cpu: max(hold.cpu, longest.cpu))
    }

    /// A real serial worker on `queue` whose results are timed when they reach main.
    func worker(on queue: DispatchQueue) -> AudioTapWorker {
        AudioTapWorker(run: { job in queue.async(execute: job) },
                       deliver: { [weak self] body in
                           DispatchQueue.main.async {
                               MainActor.assumeIsolated {
                                   let hold = MainThreadWatchdog.measure { body() }
                                   self?.record(hold, "a tap result reaching main")
                               }
                           }
                       })
    }

    var report: String {
        "hangs: \(hangs); longest \(longest); largest heartbeat gap \(largestGap) over \(beats) beats"
    }
}

/// H7 stress scenarios under the watchdog: the Island with music playing, a fake Core Audio whose
/// every tap create blocks its queue (a busy coreaudiod), and a real worker queue. No step and no
/// tap result may block the main thread for more than 100 ms, every Core Audio call stays off
/// main, and the tap is never churned.
@MainActor @Suite struct IslandMainThreadWatchdogTests {
    static let spotify = Activity(id: IslandMediaSource.activityID(bundleID: "com.spotify.client"), kind: .nowPlaying,
                                  lifetime: .ongoing, glyph: ActivityGlyph(symbol: "play.fill"), readout: .text("Playing"),
                                  title: "Spotify")
    static let music = Activity(id: IslandMediaSource.activityID(bundleID: "com.apple.Music"), kind: .nowPlaying,
                                lifetime: .ongoing, glyph: ActivityGlyph(symbol: "play.fill"), readout: .text("Playing"),
                                title: "Music")

    /// One scenario's Island, watchdog and worker queue.
    @MainActor final class Fixture {
        let watchdog: MainThreadWatchdog
        let queue: DispatchQueue
        let gate: DispatchSemaphore
        let h: IslandHarness
        let controller: IslandController

        /// Each tap create blocks its queue for `createSeconds`, or with nil until `gate` is
        /// signalled (no time cap).
        init(createSeconds: Double? = 0.25) {
            let watchdog = MainThreadWatchdog()
            let queue = DispatchQueue(label: "dev.qalm.tests.island.watchdog")
            let gate = DispatchSemaphore(value: 0)
            self.watchdog = watchdog
            self.queue = queue
            self.gate = gate
            h = IslandHarness(tapBackend: FakeTapBackend(startGate: gate, startBlockSeconds: createSeconds),
                              tapWorker: watchdog.worker(on: queue))
            h.settings.set(.islandAudioCapturePermission, .granted)
            h.settings.set(.islandLiveMusicWaveform, true)
            controller = h.makeController()
            watchdog.start()
        }

        var surface: FakeSurface { h.surfaces.live[0] }
        var backend: FakeTapBackend { h.tapBackend }

        /// Runs one step on main, then lets main breathe until the next heartbeat.
        func run(_ name: String, _ body: () -> Void) async {
            watchdog.step(name, body)
            await watchdog.nextBeat()
        }

        /// Waits until the worker queue is idle and no build is in flight.
        func settle() async {
            var idleHops = 0, hops = 0
            while idleHops < 3, hops < 200 {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    queue.async { DispatchQueue.main.async { done.resume() } }
                }
                hops += 1
                idleHops = controller.meter?.isBuilding == true ? 0 : idleHops + 1
            }
        }

        func playSpotify() async {
            await run("start and play") {
                controller.start()
                h.activities.post(IslandMainThreadWatchdogTests.spotify)
            }
            await settle()
        }

        func enterFullScreen() {
            h.system.windows.append(IslandWindowInfo(number: 9, layer: 0, bounds: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                                     ownerPID: 77, ownerName: "Game"))
            h.system.send(.spaceChanged)
        }

        func leaveFullScreen() {
            h.system.windows.removeAll()
            h.system.send(.spaceChanged)
        }

        /// Stops the Island, waits for the teardown off main, and checks the watchdog.
        func finish(sourceLocation: SourceLocation = #_sourceLocation) async {
            await run("stop") { controller.stop() }
            await settle()
            watchdog.stop()
            #expect(backend.activeTaps == 0, sourceLocation: sourceLocation)
            #expect(backend.mainThreadCalls == 0, "Core Audio ran on main", sourceLocation: sourceLocation)
            #expect(watchdog.beats > 0, sourceLocation: sourceLocation)
            #expect(watchdog.hangs.isEmpty, Comment(rawValue: watchdog.report),
                    sourceLocation: sourceLocation)
        }
    }

    /// The music face's whole lifecycle (`IslandTransitionTests`' meter test) on a real serial
    /// worker queue, so ordering between main and the worker shows: results arrive later, and
    /// changes land while a tap is still being made.
    @Test func theMusicFaceLifecycleOnARealQueue() async throws {
        let f = Fixture()
        f.backend.running["com.apple.Music"] = [9]
        await f.playSpotify()
        let meter = try #require(f.controller.meter)
        #expect(meter.isTapping)
        #expect(f.h.ticker.active == 1)
        #expect(meter.isObservingSystem)

        await f.run("lock") { f.h.power.isScreenAsleepOrLocked = true }
        #expect(f.h.ticker.active == 0 && meter.isTapping)
        await f.run("unlock") { f.h.power.isScreenAsleepOrLocked = false }
        await f.run("full screen") { f.enterFullScreen() }
        #expect(f.h.ticker.active == 0 && meter.isTapping)
        await f.run("windowed") { f.leaveFullScreen() }
        await f.settle()
        #expect(f.h.ticker.active == 1)
        #expect(f.backend.starts == 1 && f.backend.stops == 0)

        // Everything at once, before any result comes back: another player, back again, a
        // Space switch, a lock and unlock, the music ending and starting.
        await f.run("burst") {
            f.h.activities.post(IslandMainThreadWatchdogTests.music)
            f.h.activities.end(id: IslandMainThreadWatchdogTests.spotify.id)
            f.h.activities.post(IslandMainThreadWatchdogTests.spotify)
            f.h.activities.end(id: IslandMainThreadWatchdogTests.music.id)
            f.enterFullScreen()
            f.h.power.isScreenAsleepOrLocked = true
            f.h.power.isScreenAsleepOrLocked = false
            f.leaveFullScreen()
            f.h.activities.end(id: IslandMainThreadWatchdogTests.spotify.id)
            f.h.activities.post(IslandMainThreadWatchdogTests.spotify)
        }
        await f.settle()
        #expect(f.backend.activeTaps == 1)                         // exactly one tap, for Spotify
        #expect(f.backend.live?.processes == [41, 42])
        #expect(meter.isTapping && !meter.isBuilding)
        #expect(f.h.ticker.active == 1)
        #expect(f.backend.starts <= 3)                             // Music, then Spotify again, at most

        // The music stops: paused for the grace period, then gone, off main.
        await f.run("stop") { f.h.activities.end(id: IslandMainThreadWatchdogTests.spotify.id) }
        #expect(meter.isTapping && f.h.ticker.active == 0)
        await f.run("grace") { f.h.scheduler.advance(by: AudioLevelMeter.teardownGraceSeconds) }
        await f.settle()
        #expect(f.backend.activeTaps == 0)
        #expect(!meter.isObservingSystem)
        await f.finish()
        #expect(f.backend.listenerCalls.isMultiple(of: 2))         // every listener add has its remove
    }

    @Test func rapidVolumeAndBrightnessKeysDuringMusic() async {
        let f = Fixture()
        await f.playSpotify()
        #expect(f.backend.starts == 1)
        for i in 0..<60 {
            await f.run("key \(i)") {
                let brightness = i.isMultiple(of: 2)
                f.h.activities.post(islandActivity(brightness ? "display.brightness" : "audio.volume",
                                                   brightness ? .brightness : .audio, .transient(seconds: 1.6),
                                                   readout: .level(Double(i % 10) / 10)))
                f.h.scheduler.advance(by: 0.05)
            }
        }
        // The volume and brightness faces queue behind each other (1.6 s each once shown).
        await f.run("the key faces end") { f.h.scheduler.advance(by: 8) }
        #expect(f.controller.content.presentation.primary?.id == IslandMainThreadWatchdogTests.spotify.id)
        await f.settle()
        #expect(f.backend.starts == 1)                             // one tap and aggregate device
        #expect(f.backend.stops == 0)
        #expect(f.h.ticker.active == 1)
        await f.finish()
    }

    @Test func rapidHoverInAndOut() async {
        let f = Fixture()
        await f.playSpotify()
        for i in 0..<40 {
            await f.run("hover \(i)") {
                f.surface.events.entered()
                f.h.scheduler.advance(by: i.isMultiple(of: 3) ? IslandConstants.hoverDwell : 0.05)
                f.surface.events.exited()
                f.h.scheduler.advance(by: 0.1)
            }
        }
        await f.settle()
        #expect(f.backend.starts == 1)
        #expect(f.backend.stops == 0)
        await f.finish()
    }

    @Test func trackChangesWhileExpanded() async {
        let f = Fixture()
        f.backend.running["com.apple.Music"] = [9]
        await f.playSpotify()
        await f.run("expand") {
            f.surface.events.entered()
            f.h.scheduler.advance(by: IslandConstants.hoverDwell)
            f.surface.events.openDetails()
        }
        for i in 0..<20 {
            await f.run("track \(i)") {
                var track = IslandMainThreadWatchdogTests.spotify
                track.title = "Track \(i)"
                f.h.activities.post(track)                         // same player, new track: same tap
                f.h.scheduler.advance(by: 0.05)
            }
        }
        await f.run("another player") {
            f.h.activities.post(IslandMainThreadWatchdogTests.music)
            f.h.activities.end(id: IslandMainThreadWatchdogTests.spotify.id)
        }
        await f.run("back to the first") {
            f.h.activities.post(IslandMainThreadWatchdogTests.spotify)
            f.h.activities.end(id: IslandMainThreadWatchdogTests.music.id)
        }
        await f.settle()
        #expect(f.backend.starts <= 3)                             // a new tap per player, never per track
        #expect(f.backend.activeTaps == 1)
        #expect(f.backend.live?.processes == [41, 42])
        await f.finish()
    }

    @Test func spaceSwitches() async {
        let f = Fixture()
        await f.playSpotify()
        for i in 0..<30 {
            await f.run("full screen \(i)") { f.enterFullScreen() }
            await f.run("back \(i)") { f.leaveFullScreen() }
        }
        await f.settle()
        #expect(f.backend.starts == 1)
        #expect(f.backend.stops == 0)
        #expect(f.h.ticker.active == 1)
        await f.finish()
    }

    /// H4 under the watchdog: lock and unlock only pause and resume the same tap.
    @Test func lockAndUnlock() async {
        let f = Fixture()
        await f.playSpotify()
        for i in 0..<20 {
            await f.run("lock \(i)") { f.h.power.isScreenAsleepOrLocked = true }
            #expect(f.h.ticker.active == 0)
            await f.run("unlock \(i)") { f.h.power.isScreenAsleepOrLocked = false }
        }
        await f.settle()
        #expect(f.backend.starts == 1)
        #expect(f.backend.stops == 0)
        #expect(f.h.ticker.active == 1)
        await f.finish()
    }

    /// A tap create that blocks until the test releases it (a busy coreaudiod, for as long as the
    /// test needs, with no time cap that could run out under load): keys, hover and Space switches
    /// stay responsive while it is being made, and the tap arrives once it answers. "Still being
    /// made" is the fake's own signal (entered and waiting), never a timing guess.
    @Test func aBlockingTapCreate() async {
        let f = Fixture(createSeconds: nil)                        // blocked until released, no time cap
        defer { f.gate.signal() }                                  // never leave the queue blocked
        await f.run("start and play") {
            f.controller.start()
            f.h.activities.post(IslandMainThreadWatchdogTests.spotify)
        }
        await f.backend.createHasBlocked()                         // the fake says: entered, waiting
        #expect(f.backend.blockedCreates == 1)
        #expect(f.controller.meter?.isBuilding == true)
        for i in 0..<20 {
            await f.run("busy \(i)") {
                f.h.activities.post(islandActivity("audio.volume", .audio, .transient(seconds: 1.6), readout: .level(0.5)))
                f.surface.events.entered()
                f.surface.events.exited()
                f.h.scheduler.advance(by: 0.05)
            }
            await f.run("space \(i)") { i.isMultiple(of: 2) ? f.enterFullScreen() : f.leaveFullScreen() }
        }
        #expect(f.backend.blockedCreates == 1)                     // still blocked, main still free
        #expect(f.controller.meter?.isBuilding == true)
        await f.run("the key faces end") { f.h.scheduler.advance(by: 3) }
        f.gate.signal()                                            // coreaudiod answers
        await f.settle()
        #expect(f.controller.meter?.isTapping == true)
        #expect(f.backend.starts == 1)
        await f.finish()
    }
}
