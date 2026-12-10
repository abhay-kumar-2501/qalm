import Foundation
import QalmCore
import Synchronization

/// How the adapter's process ended.
struct IslandStreamExit: Sendable, Equatable {
    var status: Int32
}

/// The adapter's long-lived `stream` process (tests pass a fake: no test starts perl).
protocol IslandNowPlayingStream: AnyObject, Sendable {
    /// Starts it. `onData` gets stdout's bytes as they come and `onExit` the end, once, on any
    /// thread. False: it could not be started (nothing runs, `onExit` is never called).
    func start(onData: @escaping @Sendable (Data) -> Void, onExit: @escaping @Sendable (IslandStreamExit) -> Void) -> Bool
    /// Ends it (SIGTERM; the adapter stops its run loop and exits). Idempotent.
    func terminate()
}

/// The system's Now Playing for any app, from the adapter's `stream`: one process while the
/// music face may need it (the Island runs with music on, and the Mac is not locked or asleep),
/// event-driven (it prints only when the system's Now Playing changes; no polling, no timer).
///
/// - Start: the stream is made (the bundle located and its signature checked, off the main
///   thread) and started. Its first line (the adapter prints the current state at once) makes it
///   `working`. No line within `startupSeconds`: it is ended (a failed run, below). No stream at
///   all (perl or the helper missing, the signature wrong): `unavailable` at once, silently.
/// - Locked or asleep: ended; on wake it starts afresh (`setWanted`). Long silence while it
///   works is normal (nothing changed), so it is never treated as a failure: no idle timer.
/// - Any unexpected end (an exit or crash, or silence at start) restarts it after
///   `backoffSeconds[n]`, at most `backoffSeconds.count` times in a row; then it is
///   `unavailable`. So it can never spin, and a fatal setup (perl, the script or the framework
///   refused, or Apple closed the door) costs at most a few tries minutes apart. It does not give
///   up for good: one more single try (a probe, no backoff set) starts on wake and after
///   `retrySeconds` (one one-shot, only while unavailable and wanted, and not when the helper is
///   missing or fails its signature check: that answer is fixed for the session). A probe keeps
///   the status `unavailable` (so the AppleScript fallback stays on) until its first line
///   arrives; a failed probe goes straight back to the next cool-down.
/// - `unavailable`: `onStatus` tells the details, which fall back to the AppleScript adapters.
/// - Not wanted (the Island stopped, quit, locked or asleep): the process is ended at once.
/// - Parsing runs on the stream's reader thread (`IslandNowPlayingParser`); the main actor only
///   gets each sanitized state, in order.
@MainActor final class IslandNowPlayingFeed {
    enum Status: Sendable, Equatable {
        case off
        case starting
        case working
        case unavailable(String)

        var isUnavailable: Bool { if case .unavailable = self { true } else { false } }
    }

    nonisolated static let startupSeconds: Double = 5
    /// Waits before each restart after a crash; its count is the most restarts per session.
    nonisolated static let backoffSeconds: [Double] = [2, 10, 60]
    /// How long an unavailable helper cools down before a fresh set of tries (a wake retries at once).
    nonisolated static let retrySeconds: Double = 300

    private(set) var status: Status = .off {
        didSet { if status != oldValue { onStatus?(status) } }
    }
    /// The latest state (nil: nothing playing, or not known).
    private(set) var current: IslandSystemNowPlaying?

    /// A new state, with the cover's bytes when the cover changed (nil state: nothing playing).
    var onUpdate: (@MainActor (IslandSystemNowPlaying?, Data?) -> Void)?
    var onStatus: (@MainActor (Status) -> Void)?

    private let makeStream: @Sendable () async -> (any IslandNowPlayingStream)?
    private let scheduler: any OneShotScheduling
    private var stream: (any IslandNowPlayingStream)?
    private var wanted = false
    /// Bumped on every start and stop: callbacks of an older run are dropped.
    private var generation = 0
    private var sawData = false
    private var startupToken: ObservationToken?
    private var restartToken: ObservationToken?
    /// The cool-down after giving up: set only while unavailable and wanted.
    private var retryToken: ObservationToken?
    private var restarts = 0
    /// A retry from `unavailable` is running: the status stays `unavailable` until its first data.
    private var probing = false
    /// Streams started this session (tests: never more than 1 + `backoffSeconds.count`, plus one per probe).
    private(set) var launches = 0

    /// One-shots pending (the startup deadline, a restart, or the unavailable cool-down): zero while it streams or is idle.
    var pendingOneShots: Int { (startupToken == nil ? 0 : 1) + (restartToken == nil ? 0 : 1) + (retryToken == nil ? 0 : 1) }
    var isRunning: Bool { stream != nil }

    /// Test hook: the work in flight (`IslandPendingWork`); nil in the app.
    private let work: IslandPendingWork?

    init(scheduler: any OneShotScheduling, makeStream: @escaping @Sendable () async -> (any IslandNowPlayingStream)?,
         work: IslandPendingWork? = nil) {
        self.scheduler = scheduler
        self.makeStream = makeStream
        self.work = work
    }

    /// Run the stream (true) or end it (false). Idempotent.
    func setWanted(_ wanted: Bool) {
        guard wanted != self.wanted else { return }
        self.wanted = wanted
        if wanted {
            restarts = 0                       // a wake starts with a full set of restarts
            retryToken = nil                   // a wake also ends an unavailable cool-down
            if stream == nil, restartToken == nil {
                probing = status.isUnavailable
                launch()
            }
        } else {
            stop()
        }
    }

    private func stop() {
        generation += 1
        probing = false
        startupToken = nil
        restartToken = nil
        retryToken = nil
        stream?.terminate()
        stream = nil
        if !status.isUnavailable { status = .off }
        publish(nil, artwork: nil)
    }

    private func launch() {
        generation += 1
        let generation = generation
        sawData = false
        if !probing { status = .starting }
        launches += 1
        let make = makeStream
        work.task { [weak self] in
            let stream = await Self.make(make)
            guard let self, self.generation == generation, self.wanted else {
                stream?.terminate()
                return
            }
            guard let stream else {
                // Fixed for the session (the check is remembered): no cool-down retry.
                self.giveUp("The Now Playing helper is missing or its signature did not check out", retry: false)
                return
            }
            self.started(stream, generation: generation)
        }
    }

    @concurrent nonisolated private static func make(_ make: @Sendable () async -> (any IslandNowPlayingStream)?) async
        -> (any IslandNowPlayingStream)? {
        await make()
    }

    private func started(_ stream: any IslandNowPlayingStream, generation: Int) {
        let reader = IslandStreamReader()
        let work = work
        let ok = stream.start(onData: { [weak self] data in
            let updates = reader.feed(data)
            guard !updates.isEmpty else { return }
            work?.begin()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.received(updates, generation: generation) }
                work?.end()
            }
        }, onExit: { [weak self] exit in
            work?.begin()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.exited(exit, generation: generation) }
                work?.end()
            }
        })
        guard ok else {
            giveUp("The Now Playing helper could not be started")
            return
        }
        self.stream = stream
        startupToken = scheduler.schedule(after: Self.startupSeconds) { [weak self] in
            guard let self, self.generation == generation, !self.sawData else { return }
            self.startupToken = nil
            self.stream?.terminate()
            self.stream = nil
            self.failedRun("The Now Playing helper said nothing")
        }
    }

    private func received(_ updates: [IslandNowPlayingParser.Update], generation: Int) {
        guard generation == self.generation, stream != nil else { return }
        if !sawData {
            sawData = true
            startupToken = nil
            probing = false
            status = .working
        }
        for update in updates {
            publish(update.state.isMedia ? update.state : nil, artwork: update.artwork)
        }
    }

    private func publish(_ state: IslandSystemNowPlaying?, artwork: Data?) {
        guard state != current || artwork != nil else { return }
        current = state
        onUpdate?(state, artwork)
    }

    private func exited(_ exit: IslandStreamExit, generation: Int) {
        guard generation == self.generation, stream != nil else { return }   // ended on purpose
        stream = nil
        startupToken = nil
        failedRun("The Now Playing helper stopped (status \(exit.status))")
    }

    /// A run ended unexpectedly: another try after the next backoff, or give up for the session.
    private func failedRun(_ reason: String) {
        if probing { giveUp(reason); return }       // a probe is one try: back to the next cool-down
        generation += 1
        publish(nil, artwork: nil)
        guard restarts < Self.backoffSeconds.count else {
            giveUp(reason)
            return
        }
        let wait = Self.backoffSeconds[restarts]
        restarts += 1
        status = .starting
        restartToken = scheduler.schedule(after: wait) { [weak self] in
            guard let self else { return }
            self.restartToken = nil
            if self.wanted, self.stream == nil, !self.status.isUnavailable { self.launch() } else if !self.wanted {
                self.status = .off
            }
        }
    }

    private func giveUp(_ reason: String, retry: Bool = true) {
        generation += 1
        probing = false
        startupToken = nil
        restartToken = nil
        stream?.terminate()
        stream = nil
        publish(nil, artwork: nil)
        status = .unavailable(reason)
        guard wanted, retry else { return }
        retryToken = scheduler.schedule(after: Self.retrySeconds) { [weak self] in
            guard let self else { return }
            self.retryToken = nil
            guard self.wanted, self.stream == nil, self.restartToken == nil, self.status.isUnavailable else { return }
            self.restarts = 0
            self.probing = true
            self.launch()
        }
    }
}

/// The parser behind a lock: the stream's reader calls it from its own thread.
final class IslandStreamReader: Sendable {
    private let parser = Mutex(IslandNowPlayingParser())

    func feed(_ data: Data) -> [IslandNowPlayingParser.Update] {
        parser.withLock { $0.feed(data) }
    }
}
