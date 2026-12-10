import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmIsland

// The Island's Now Playing for any app (the bundled mediaremote-adapter's `stream`). No test
// starts perl or any process, shows anything on screen, or reads this Mac's Now Playing: the
// stream and the sender are fakes, fed hand-written JSONL fixtures (no personal data).

// MARK: - Fixtures (the adapter's `stream --micros` format, written by hand)

enum NowPlayingFixtures {
    static let chrome = "com.google.Chrome"
    static let spotify = "com.spotify.client"
    static let player = "org.example.player"

    /// A solid 16 px PNG, base64.
    static func artwork(r: Double, g: Double, b: Double) -> String {
        IslandMusicArtTests.png(r: r, g: g, b: b).base64EncodedString()
    }

    /// One full line for `bundleID`.
    static func full(_ bundleID: String, title: String = "Track One", artist: String = "Artist A", playing: Bool = true,
                     commands: [Int] = [0, 1, 2, 4, 5], artwork: String? = nil, parent: String? = nil) -> String {
        var payload: [String: Any] = [
            "bundleIdentifier": bundleID, "processIdentifier": 4242, "title": title, "artist": artist,
            "album": "Album A", "playing": playing, "playbackRate": playing ? 1 : 0,
            "durationMicros": 215_000_000, "elapsedTimeMicros": 12_000_000,
            "timestampEpochMicros": 1_765_000_000_000_000,
            "supportedCommands": commands.map { ["id": $0, "enabled": true, "name": "c\($0)"] },
        ]
        if let artwork { payload["artworkData"] = artwork; payload["artworkMimeType"] = "image/png" }
        if let parent { payload["parentApplicationBundleIdentifier"] = parent }
        return line(diff: false, payload)
    }

    static func diff(_ payload: [String: Any]) -> String { line(diff: true, payload) }

    static let nothing = #"{"type":"data","diff":false,"payload":{}}"#

    static func line(diff: Bool, _ payload: [String: Any]) -> String {
        let object: [String: Any] = ["type": "data", "diff": diff, "payload": payload]
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    /// A recorded session: a track starts, pauses, the next track arrives, then nothing plays.
    static let session = [
        full(player, title: "Track One"),
        diff(["playing": false, "playbackRate": 0]),
        full(player, title: "Track Two", artist: "Artist B"),
        diff(["artist": NSNull()]),
        nothing,
    ].joined(separator: "\n") + "\n"
}

// MARK: - Fakes

/// The stream: no process. Tests push its bytes and end it.
final class FakeNowPlayingStream: IslandNowPlayingStream, @unchecked Sendable {
    private let lock = NSLock()
    private var onData: (@Sendable (Data) -> Void)?
    private var onExit: (@Sendable (IslandStreamExit) -> Void)?
    private(set) var started = 0
    private(set) var terminated = 0
    var startResult = true

    func start(onData: @escaping @Sendable (Data) -> Void, onExit: @escaping @Sendable (IslandStreamExit) -> Void) -> Bool {
        lock.withLock {
            started += 1
            self.onData = onData
            self.onExit = onExit
        }
        return startResult
    }

    func terminate() { lock.withLock { terminated += 1 } }

    func emit(_ text: String) { lock.withLock { onData }?(Data(text.utf8)) }
    func emitLine(_ line: String) { emit(line + "\n") }
    func exit(_ status: Int32 = 1) { lock.withLock { onExit }?(IslandStreamExit(status: status)) }
}

/// Makes fresh fake streams (or none: a missing or unsigned helper).
final class FakeStreamFactory: Sendable {
    private let state = Mutex<(made: [FakeNowPlayingStream], missing: Bool)>(([], false))
    init(missing: Bool = false) { state.withLock { $0.missing = missing } }
    var made: [FakeNowPlayingStream] { state.withLock { $0.made } }
    var last: FakeNowPlayingStream? { made.last }

    func make() -> (any IslandNowPlayingStream)? {
        state.withLock { s in
            guard !s.missing else { return nil }
            let stream = FakeNowPlayingStream()
            s.made.append(stream)
            return stream
        }
    }
}

/// Records sends; each can be held until released, and answers `result`.
final class FakeCommandSender: IslandMediaCommandSending {
    private struct State {
        var requests: [IslandMediaRequest] = []
        var result = true
        var hold = false
        var released = 0
        var onMain: [Bool] = []
        var unusable = false
        /// Held sends, by their 1-based index.
        var waiting: [(index: Int, continuation: CheckedContinuation<Void, Never>)] = []
    }
    private let state = Mutex(State())
    /// Held sends are parked here: they wait for the test, so they never keep a wait going.
    let work: IslandPendingWork?

    init(work: IslandPendingWork? = nil) { self.work = work }

    var requests: [IslandMediaRequest] { state.withLock { $0.requests } }
    /// The transport commands sent (seeks left out).
    var sent: [IslandMediaCommand] {
        requests.compactMap { if case .command(let c) = $0 { c } else { nil } }
    }
    var seeks: [Int64] { requests.compactMap { if case .seek(let m) = $0 { m } else { nil } } }
    var onMain: [Bool] { state.withLock { $0.onMain } }
    var result: Bool {
        get { state.withLock { $0.result } }
        set { state.withLock { $0.result = newValue } }
    }
    /// The helper itself cannot be used (the signature check failed, it did not start).
    var unusable: Bool {
        get { state.withLock { $0.unusable } }
        set { state.withLock { $0.unusable = newValue } }
    }
    var hold: Bool {
        get { state.withLock { $0.hold } }
        set {
            state.withLock { $0.hold = newValue }
            if !newValue { resumeReleased(all: true) }
        }
    }
    func release() {
        state.withLock { $0.released += 1 }
        resumeReleased(all: false)
    }

    private func resumeReleased(all: Bool) {
        let ready = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            let released = s.released
            let ready = s.waiting.filter { all || $0.index <= released }.map(\.continuation)
            s.waiting.removeAll { all || $0.index <= released }
            return ready
        }
        for continuation in ready {
            work?.unpark()                // in flight again from now, until its result lands
            continuation.resume()
        }
    }

    func send(_ request: IslandMediaRequest) async -> IslandSendResult {
        let onMain = pthread_main_np() != 0
        let index = state.withLock { s -> Int in
            s.requests.append(request)
            s.onMain.append(onMain)
            return s.requests.count
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let held = state.withLock { s -> Bool in
                guard s.hold, s.released < index else { return false }
                s.waiting.append((index, continuation))
                work?.park()
                return true
            }
            if !held { continuation.resume() }
        }
        if unusable { return .unusable }
        return result ? .success : .failed
    }
}

// MARK: - Tests

// A backstop only: the waits are deterministic (`IslandPendingWork`) and never end on a clock.
// Swift Testing times a test from its start, which in the full parallel run includes queueing
// behind every other main-actor suite (about 70 s here), so the limit sits well above that.
@MainActor @Suite(.timeLimit(.minutes(5))) struct IslandNowPlayingAnySourceTests {
    typealias F = NowPlayingFixtures

    let scheduler = ManualScheduler()
    let work = IslandPendingWork()
    let factory: FakeStreamFactory
    let sender: FakeCommandSender
    let runner = FakeScriptRunner()
    let permission = FakePermission()
    let notifications = FakePlayerNotifications()
    let feed: IslandNowPlayingFeed
    let details: IslandNowPlayingDetails

    init() { self.init(missing: false) }

    init(missing: Bool) {
        let factory = FakeStreamFactory(missing: missing)
        self.factory = factory
        sender = FakeCommandSender(work: work)
        feed = IslandNowPlayingFeed(scheduler: scheduler, makeStream: { factory.make() }, work: work)
        details = IslandNowPlayingDetails(adapters: [SpotifyAdapter(), MusicAdapter()], runner: runner,
                                          permission: permission, notifications: notifications,
                                          fetcher: FakeArtworkFetcher(work: work), feed: feed, sender: sender,
                                          scheduler: scheduler, work: work)
    }

    /// Waits until `condition` holds or nothing started is still in flight (no clock; see
    /// `IslandMusicArtTests.settle`).
    func settle(_ condition: @MainActor () -> Bool) async {
        await IslandMusicArtTests.settle(work, condition)
    }

    /// Lets all pending work finish (for a negative check): returns once nothing is in flight.
    func drain() async { await settle { false } }

    /// Runs the feed with a working stream, showing `line`.
    func working(_ line: String = F.full(F.chrome)) async throws -> FakeNowPlayingStream {
        details.setActive(true)
        await settle { factory.last != nil && feed.isRunning }
        let stream = try #require(factory.last)
        stream.emitLine(line)
        await settle { feed.status == .working && details.system != nil }
        return stream
    }

    // MARK: Parsing and diff merging

    @Test func aRecordedSessionMergesFullLinesAndDiffs() {
        var parser = IslandNowPlayingParser()
        let updates = parser.feed(Data(F.session.utf8))
        #expect(updates.count == 5)
        #expect(updates[0].state.title == "Track One" && updates[0].state.playing == true)
        #expect(updates[0].state.duration == 215 && updates[0].state.elapsed == 12)
        #expect(updates[0].state.commands == [0, 1, 2, 4, 5])
        // A diff changes only what it names.
        #expect(updates[1].state.title == "Track One" && updates[1].state.playing == false && updates[1].state.playbackRate == 0)
        // A full line replaces everything.
        #expect(updates[2].state.title == "Track Two" && updates[2].state.artist == "Artist B" && updates[2].state.playing == true)
        // null removes a key.
        #expect(updates[3].state.artist == nil && updates[3].state.title == "Track Two")
        // An empty payload: nothing playing.
        #expect(!updates[4].state.isMedia && updates[4].state.bundleID == nil)
    }

    @Test func linesSplitAcrossChunksAreJoined() {
        var parser = IslandNowPlayingParser()
        let line = F.full(F.player) + "\n"
        let bytes = Array(line.utf8)
        var updates: [IslandNowPlayingParser.Update] = []
        for chunk in stride(from: 0, to: bytes.count, by: 7) {
            updates += parser.feed(Data(bytes[chunk..<min(chunk + 7, bytes.count)]))
        }
        #expect(updates.count == 1 && updates[0].state.title == "Track One")
    }

    @Test func anOversizedLineIsDroppedAndTheNextLineStillParses() {
        var parser = IslandNowPlayingParser()
        let huge = Data(repeating: UInt8(ascii: "a"), count: IslandNowPlayingParser.maxLineBytes / 2)
        // More than the cap without a newline, in pieces: never buffered past it.
        #expect(parser.feed(huge).isEmpty)
        #expect(parser.feed(huge).isEmpty)
        #expect(parser.feed(huge).isEmpty)
        let updates = parser.feed(Data(("tail\n" + F.full(F.player) + "\n").utf8))
        #expect(updates.count == 1 && updates[0].state.title == "Track One")
        #expect(parser.droppedLines == 1)
    }

    @Test func nonJSONAndForeignLinesAreIgnored() {
        var parser = IslandNowPlayingParser()
        let junk = "Warning: something\n{\"type\":\"error\",\"payload\":{}}\n[1,2]\nnot json\n\n"
        #expect(parser.feed(Data(junk.utf8)).isEmpty)
        #expect(parser.droppedLines == 4)
        #expect(parser.feed(Data((F.full(F.player) + "\n").utf8)).count == 1)
    }

    @Test func untrustedValuesAreCappedOrRefused() throws {
        var parser = IslandNowPlayingParser()
        let long = String(repeating: "x", count: 5000)
        let updateOpt = parser.apply(line: Data(F.line(diff: false, [
            "bundleIdentifier": "bad id/../x", "parentApplicationBundleIdentifier": "com.example.ok",
            "title": "Line\none\u{0007}" + long, "artist": "   ", "playing": 1,
            "durationMicros": 1e300, "elapsedTimeMicros": -5, "playbackRate": 1000,
            "timestampEpochMicros": 1, "supportedCommands": (0..<500).map { ["id": $0 % 6, "enabled": true] },
        ]).utf8))
        let update = try #require(updateOpt)
        let state = update.state
        #expect(state.bundleID == nil && state.parentBundleID == "com.example.ok")
        let title = try #require(state.title)
        #expect(title.count == IslandNowPlayingParser.maxTextLength && title.hasPrefix("Line one "))
        #expect(!title.contains("\n") && !title.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
        #expect(state.artist == nil)                         // blank
        #expect(state.playing == nil)                        // a number is not a boolean
        #expect(state.duration == nil && state.elapsed == nil && state.playbackRate == nil && state.timestamp == nil)
        #expect(state.commands == [0, 1, 2, 3, 4, 5])
        // A diff whose duration is not finite or a boolean clears it, never keeps nonsense.
        var good = IslandNowPlayingParser()
        _ = good.feed(Data((F.full(F.player) + "\n").utf8))
        let clearedUpdate = good.apply(line: Data(F.diff(["durationMicros": true]).utf8))
        let cleared = try #require(clearedUpdate)
        #expect(cleared.state.duration == nil && cleared.state.title == "Track One")
        #expect(IslandNowPlayingParser.number(Double.infinity, in: 0...1e12) == nil)
        #expect(IslandNowPlayingParser.number(Double.nan, in: 0...1e12) == nil)
    }

    @Test func artworkIsCappedKeyedAndHandedOverOnlyWhenItChanges() throws {
        var parser = IslandNowPlayingParser()
        let red = F.artwork(r: 0.9, g: 0.1, b: 0.1)
        let firstUpdate = parser.apply(line: Data(F.full(F.player, artwork: red).utf8))
        let first = try #require(firstUpdate)
        let key = try #require(first.state.artworkKey)
        #expect(first.artwork != nil)
        // The same cover again (a full line for the same track): no bytes handed over.
        let againUpdate = parser.apply(line: Data(F.full(F.player, artwork: red).utf8))
        let again = try #require(againUpdate)
        #expect(again.state.artworkKey == key && again.artwork == nil)
        // A diff without the key keeps it; null removes it.
        let pausedUpdate = parser.apply(line: Data(F.diff(["playing": false]).utf8))
        let paused = try #require(pausedUpdate)
        #expect(paused.state.artworkKey == key)
        let removedUpdate = parser.apply(line: Data(F.diff(["artworkData": NSNull()]).utf8))
        let removed = try #require(removedUpdate)
        #expect(removed.state.artworkKey == nil)
        // Too large, or not base64: refused.
        let tooLarge = String(repeating: "A", count: (IslandNowPlayingParser.maxArtworkBytes / 3 + 2) * 4)
        #expect(IslandNowPlayingParser.artwork(tooLarge) == nil)
        #expect(IslandNowPlayingParser.artwork("%%%not base64%%%") == nil)
        #expect(IslandNowPlayingParser.artwork(123) == nil)
    }

    @Test func elapsedTimeIsExtrapolatedOnlyWhilePlayingAndClamped() {
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)
        var state = IslandSystemNowPlaying(playing: true, playbackRate: 1, duration: 100, elapsed: 10, timestamp: t0)
        #expect(state.elapsed(at: t0.addingTimeInterval(5)) == 15)
        #expect(state.elapsed(at: t0.addingTimeInterval(500)) == 100)
        state.playing = false
        #expect(state.elapsed(at: t0.addingTimeInterval(5)) == 10)
    }

    // MARK: Commands and gating

    @Test func buttonsFollowTheSupportedCommands() {
        typealias S = IslandSystemNowPlaying
        #expect(S.command(for: .playPause, commands: [0, 1], playing: true) == .pause)
        #expect(S.command(for: .playPause, commands: [0, 1], playing: false) == .play)
        #expect(S.command(for: .playPause, commands: [2], playing: true) == .togglePlayPause)   // toggle-only: the toggle
        #expect(S.command(for: .playPause, commands: [4, 5], playing: true) == nil)
        #expect(S.command(for: .next, commands: [4], playing: true) == .nextTrack)
        #expect(S.command(for: .previous, commands: [4], playing: true) == nil)
        #expect(S.command(for: .next, commands: nil, playing: true) == nil)      // not reported: no buttons
        // Only MediaRemote's literal IDs ever reach `send`.
        #expect(IslandMediaCommand.allCases.map(\.rawValue) == [0, 1, 2, 4, 5])
        #expect(IslandAdapterPaths.sendArguments(.nextTrack) == ["send", "4"])
        #expect(IslandAdapterPaths.streamArguments == ["stream", "--debounce=100", "--micros"])
    }

    @Test func theFaceOffersOnlyWhatThePlayerSupports() async throws {
        _ = try await working(F.full(F.chrome, commands: [2, 4]))
        #expect(details.controls(for: F.chrome) == [.playPause, .next])
        #expect(details.controls(for: F.spotify).isEmpty)                   // another app
        let stream = try #require(factory.last)
        stream.emitLine(F.diff(["supportedCommands": []]))
        await settle { details.system?.commands == [] }
        #expect(details.controls(for: F.chrome).isEmpty)
    }

    @Test func aBurstOfPressesKeepsOneSendInFlightAndTheLatestWins() async throws {
        _ = try await working()
        sender.hold = true
        details.perform(.next, for: F.chrome)
        await settle { sender.sent.count == 1 }
        details.perform(.previous, for: F.chrome)
        details.perform(.next, for: F.chrome)
        details.perform(.previous, for: F.chrome)
        await drain()
        #expect(sender.sent == [.nextTrack])                // one in flight
        sender.release()
        await settle { sender.sent.count == 2 }
        sender.release()
        await drain()
        #expect(sender.sent == [.nextTrack, .previousTrack])   // only the latest of the burst
        #expect(sender.onMain.allSatisfy { !$0 })              // never on the main thread
    }

    @Test func theActionsRowFitsItsHitTargets() {
        #expect(IslandConstants.expandedActionsHeight >= IslandTransportButton.hitSide)
    }

    @Test func aSeekAndAPressCoalesceSeparatelyAndNeitherIsDropped() async throws {
        let coalescer = IslandCommandCoalescer(sender: sender, work: work)
        sender.hold = true
        coalescer.press(.command(.nextTrack), for: F.chrome, control: .next)
        await settle { sender.requests.count == 1 }
        coalescer.press(.seek(micros: 1_000_000), for: F.chrome, control: nil)
        coalescer.press(.command(.previousTrack), for: F.chrome, control: .previous)
        coalescer.press(.seek(micros: 2_000_000), for: F.chrome, control: nil)
        coalescer.press(.command(.togglePlayPause), for: F.chrome, control: .playPause)
        await drain()
        #expect(sender.requests.count == 1)                   // still one in flight
        #expect(coalescer.queue.count == 2)                   // one press, one seek
        sender.release()
        await settle { sender.requests.count == 2 }
        sender.release()
        await settle { sender.requests.count == 3 }
        sender.release()
        await drain()
        #expect(sender.requests == [.command(.nextTrack), .seek(micros: 2_000_000), .command(.togglePlayPause)])
    }

    @Test func playPauseFlipsAtOnceAndTheStreamConfirmsIt() async throws {
        let stream = try await working()
        #expect(details.isPlaying(F.chrome) == true)
        details.perform(.playPause, for: F.chrome)
        #expect(details.isPlaying(F.chrome) == false)             // at once, before any send
        #expect(details.detail(for: F.chrome)?.state == .paused)
        await settle { sender.sent == [.pause] }
        stream.emitLine(F.diff(["playing": false]))
        await settle { details.optimistic == nil }
        #expect(details.isPlaying(F.chrome) == false)
        #expect(scheduler.pending == 0)                            // nothing left ticking
    }

    @Test func aFailedSendRevertsTheFlip() async throws {
        _ = try await working()
        sender.result = false
        details.perform(.playPause, for: F.chrome)
        #expect(details.isPlaying(F.chrome) == false)
        await settle { details.optimistic == nil }
        #expect(details.isPlaying(F.chrome) == true)               // back to what the stream said
        #expect(!details.sendFailed)                               // one refusal keeps the buttons
        #expect(details.controls(for: F.chrome).contains(.next))
    }

    /// Presses `control` and waits until `count` sends happened and their results were handled.
    func press(_ control: IslandMediaControl, count: Int, key: String = F.chrome) async {
        details.perform(control, for: key)
        await settle { sender.requests.count >= count }
        await drain()
    }

    @Test func threeFailuresInARowFallBackAndASuccessStartsTheCountAgain() async throws {
        _ = try await working()
        sender.result = false
        await press(.next, count: 1)
        await press(.next, count: 2)
        #expect(!details.sendFailed && details.controls(for: F.chrome).contains(.next))
        sender.result = true
        await press(.next, count: 3)                               // a success: the count starts again
        sender.result = false
        await press(.next, count: 4)
        await press(.next, count: 5)
        #expect(!details.sendFailed)                               // two in a row after the success
        await press(.next, count: 6)
        #expect(details.sendFailed)                                // the third in a row
        #expect(details.controls(for: F.chrome).isEmpty)
    }

    @Test func playPauseIsNeverAToggleSoALateCompletionAndTheRetryLandOnTheIntendedState() async throws {
        runner.result = IslandMusicArtTests.spotifyFields()
        _ = try await working(F.full(F.spotify, commands: [0, 1, 4, 5]))  // explicit play/pause listed
        details.follow(F.spotify)
        sender.unusable = true                                           // the adapter's send fails (it may still complete late)
        details.perform(.playPause, for: F.spotify)                       // playing: the press asks for pause
        await settle { runner.calls.contains { $0.script.contains("to pause") } }
        await drain()
        // The player, which applies explicit commands idempotently: the adapter completes late, then the retry.
        var playing = true
        for request in sender.requests {
            if case .command(.pause) = request { playing = false } else if case .command(.play) = request { playing = true }
            if case .command(.togglePlayPause) = request { Issue.record("a toggle was sent") }
        }
        for call in runner.calls where call.script.contains("to pause") || call.script.contains("to play") {
            playing = call.script.contains("to play")
        }
        #expect(sender.requests == [.command(.pause)])
        #expect(runner.calls.allSatisfy { !$0.script.contains("playpause") })
        #expect(playing == false)                                         // the intended state
    }

    /// Latched while the AppleScript route has no details yet: the press waits for them.
    func latchedWithoutScriptDetails() async throws {
        runner.outcome = .failed                                          // nothing readable yet
        _ = try await working(F.full(F.spotify))
        details.follow(F.spotify)
        sender.unusable = true
        details.perform(.next, for: F.spotify)
        await settle { details.sendFailed && details.followed == F.spotify }
        await drain()
        #expect(!runner.calls.contains { $0.script.contains("next track") })
    }

    @Test func aDeferredRetryRunsOnceWhenTheDetailsArriveInTime() async throws {
        try await latchedWithoutScriptDetails()
        scheduler.advance(by: IslandNowPlayingDetails.optimisticSeconds - 1)
        runner.result = IslandMusicArtTests.spotifyFields()
        details.playerChanged(reportedState: nil)
        await settle { runner.calls.contains { $0.script.contains("next track") } }
        details.playerChanged(reportedState: nil)                         // another read: no second send
        await drain()
        #expect(runner.calls.filter { $0.script.contains("next track") }.count == 1)
    }

    @Test func aDeferredRetryIsDroppedOnceItsTimeIsUp() async throws {
        try await latchedWithoutScriptDetails()
        scheduler.advance(by: IslandNowPlayingDetails.optimisticSeconds)
        runner.result = IslandMusicArtTests.spotifyFields()
        details.playerChanged(reportedState: nil)
        await settle { details.detail(for: F.spotify) != nil }
        await drain()
        #expect(!runner.calls.contains { $0.script.contains("next track") })
    }

    @Test func aToggleOnlyPlayerGetsTheToggleAndKeepsItsControls() async throws {
        _ = try await working(F.full(F.chrome, commands: [2, 4, 5]))
        sender.result = true
        await press(.playPause, count: 1)
        #expect(sender.sent == [.togglePlayPause])
        #expect(!details.sendFailed && details.controls(for: F.chrome).contains(.playPause))
    }

    @Test func anUnusableHelperFallsBackAtOnce() async throws {
        _ = try await working()
        sender.unusable = true
        await press(.next, count: 1)
        #expect(details.sendFailed)
    }

    @Test func aFailureLatchesTheRouteWithoutSendingThePressTwice() async throws {
        runner.result = IslandMusicArtTests.spotifyFields()
        _ = try await working(F.full(F.spotify))
        details.follow(F.spotify)
        sender.result = false
        await press(.next, count: 1, key: F.spotify)
        await press(.next, count: 2, key: F.spotify)               // two misses; the third latches
        #expect(!details.sendFailed)
        sender.hold = true
        details.perform(.next, for: F.spotify)
        await settle { sender.requests.count == 3 }
        details.perform(.previous, for: F.spotify)                 // queued behind the first
        await drain()
        #expect(sender.requests.count == 3)
        for _ in 0..<3 { sender.release() }                        // the first one fails: the route latches
        await settle { details.sendFailed }
        await settle { runner.calls.contains { $0.script.contains("next track") } }
        await drain()
        #expect(sender.requests.count == 3)                        // the queued press never reached the adapter
        let next = runner.calls.filter { $0.script.contains("next track") }.count
        #expect(next == 1)                                         // the failed press went over AppleScript once
        #expect(runner.calls.filter { $0.script.contains("previous track") }.isEmpty)
    }

    @Test func anUnconfirmedFlipRevertsAfterTheSendTimeout() async throws {
        _ = try await working()
        details.perform(.playPause, for: F.chrome)
        await settle { sender.sent.count == 1 }
        #expect(details.isPlaying(F.chrome) == false)
        scheduler.advance(by: IslandNowPlayingDetails.optimisticSeconds)
        #expect(details.isPlaying(F.chrome) == true)
        #expect(!details.sendFailed)
    }

    @Test func aFailedSendFallsBackToAppleScriptForSpotify() async throws {
        runner.result = IslandMusicArtTests.spotifyFields()
        _ = try await working(F.full(F.spotify))
        details.follow(F.spotify)
        #expect(details.followed == nil)                          // the system route: no scripts
        sender.unusable = true
        details.perform(.next, for: F.spotify)
        await settle { details.sendFailed && details.followed == F.spotify }
        // Spotify now reads and sends over AppleScript (with its permission).
        await settle { details.reads > 0 }
        runner.result = [.text("ok")]
        details.perform(.next, for: F.spotify)
        await settle { runner.calls.contains { $0.script.contains("next track") } }
        #expect(details.scriptCommands >= 1)
        #expect(runner.calls.allSatisfy { !$0.onMain })
    }

    // MARK: Details for any app

    @Test func anyAppTheSystemReportsGetsTitleArtistAndCover() async throws {
        let stream = try await working(F.full(F.chrome, artwork: F.artwork(r: 0.1, g: 0.2, b: 0.9)))
        await settle { details.systemArt != nil }
        let detail = try #require(details.detail(for: F.chrome))
        #expect(detail.title == "Track One" && detail.artist == "Artist A" && detail.state == .playing)
        let tint = try #require(detail.art?.tint)
        #expect(tint.b > 0.6)                                      // bars colored from the cover
        #expect(max(detail.art!.image.width, detail.art!.image.height) <= IslandArtworkLoader.pixelSide)
        #expect(details.detail(for: F.spotify) == nil)
        // A helper process plays for its app.
        stream.emitLine(F.full("com.google.Chrome.helper", title: "Track Two"))
        await settle { details.system?.title == "Track Two" }
        #expect(details.detail(for: F.chrome)?.title == "Track Two")
        // Nothing playing: the generic face.
        stream.emitLine(F.nothing)
        await settle { details.system == nil }
        #expect(details.detail(for: F.chrome) == nil && details.systemArt == nil)
    }

    @Test func webAudioTakesTheDetailsOfAPlayingBrowserOnly() async throws {
        let web = IslandMediaSource.webAudioID
        details.isWebHost = { $0 == "com.apple.Safari" }
        let stream = try await working(F.full("com.apple.Safari"))
        let detail = try #require(details.detail(for: web))
        #expect(detail.bundleID == "com.apple.Safari" && detail.title == "Track One")   // the icon is Safari's
        stream.emitLine(F.diff(["playing": false]))
        await settle { details.system?.playing == false }
        #expect(details.detail(for: web) == nil)                  // paused elsewhere: not this web audio
        stream.emitLine(F.full(F.spotify))
        await settle { details.system?.bundleID == F.spotify }
        #expect(details.detail(for: web) == nil)                  // not a browser
        #expect(IslandMediaSource.mediaKey(fromActivityID: IslandMediaSource.activityID(bundleID: web)) == web)
        #expect(IslandMediaSource.mediaKey(fromActivityID: IslandMediaSource.activityID(bundleID: F.chrome)) == F.chrome)
    }

    @Test func everyMusicFacePlansTheCoverWidthSoItNeverResizes() {
        let chrome = Activity(id: IslandMediaSource.activityID(bundleID: F.chrome), kind: .nowPlaying, lifetime: .ongoing,
                              glyph: ActivityGlyph(symbol: "play.fill"), readout: .text("Playing"), title: "Google Chrome")
        let face = IslandFace(chrome)
        #expect(face.showsCover && face.mediaKey == F.chrome)
        let volume = Activity(id: "audio.volume", kind: .audio, lifetime: .transient(seconds: 2),
                              glyph: ActivityGlyph(symbol: "speaker.wave.2.fill"), readout: .level(0.5), title: "Volume")
        #expect(!IslandFace(volume).showsCover && IslandFace(volume).mediaKey == nil)
    }

    @Test func transportButtonsAppearUnderTheMusicFace() async throws {
        _ = try await working(F.full(F.chrome, commands: [0, 1, 4, 5]))
        let actions = IslandContentModel.transportActions(details, key: F.chrome)
        #expect(actions.map(\.id) == ["island.music.previous", IslandContentModel.playPauseActionID, "island.music.next"])
        try #require(actions.count == 3)
        #expect(actions[1].title == "Pause" && actions[1].symbol == "pause.fill")
        actions[1].run()
        let flipped = IslandContentModel.transportActions(details, key: F.chrome)
        try #require(flipped.count == 3)
        #expect(flipped[1].title == "Play" && flipped[1].symbol == "play.fill")
    }

    // MARK: The stream's lifecycle

    @Test func theStreamRunsOnlyWhileWantedAndIsIdleOnceWorking() async throws {
        #expect(factory.made.isEmpty)                              // nothing until the source installs
        let stream = try await working()
        #expect(feed.pendingOneShots == 0 && scheduler.pending == 0)   // event-driven: no timer at all
        details.setSuspended(true)                                // locked or asleep
        #expect(stream.terminated == 1 && !feed.isRunning && details.system == nil)
        details.setSuspended(false)                               // wake: a fresh stream
        await settle { factory.made.count == 2 && feed.isRunning }
        try #require(factory.made.count == 2)
        details.setActive(false)                                  // the Island stopped or qalm quits
        #expect(factory.made[1].terminated == 1 && !feed.isRunning)
    }

    @Test func aStreamEndedOnPurposeCannotRestartOrPublishAnything() async throws {
        let stream = try await working()
        details.setSuspended(true)
        #expect(stream.terminated == 1)
        stream.emitLine(F.full(F.chrome, title: "Late"))          // a line and an exit that were already on their way
        stream.exit(1)
        await drain()
        #expect(scheduler.pending == 0 && details.system == nil && factory.made.count == 1)
        #expect(!feed.isRunning)
    }

    @Test func aWakeStartsWithAFullSetOfRestarts() async throws {
        var current = try await working()
        for (index, _) in IslandNowPlayingFeed.backoffSeconds.enumerated() {
            current.exit(1)
            await settle { !feed.isRunning && scheduler.pending == 1 }
            scheduler.advance(by: IslandNowPlayingFeed.backoffSeconds[index])
            await settle { factory.made.count == index + 2 && feed.isRunning }
            current = try #require(factory.last)
            current.emitLine(F.full(F.chrome))
            await settle { feed.status == .working }
        }
        details.setSuspended(true)
        details.setSuspended(false)                               // wake
        await settle { factory.made.count == IslandNowPlayingFeed.backoffSeconds.count + 2 && feed.isRunning }
        let fresh = try #require(factory.last)
        fresh.emitLine(F.full(F.chrome))
        await settle { feed.status == .working }
        fresh.exit(1)
        await settle { scheduler.pending == 1 }                    // restarts again instead of giving up
        #expect(!feed.status.isUnavailable)
    }

    @Test func joinersAndPersianSurviveWhileBidiControlsAreStripped() {
        let family = "👨‍👩‍👧‍👦 mix"
        #expect(IslandNowPlayingParser.text(family) == family)
        let persian = "می\u{200C}خواهم"                            // a ZWNJ inside the word
        #expect(IslandNowPlayingParser.text(persian) == persian)
        #expect(IslandNowPlayingParser.text("a\u{202E}b\u{2066}c\u{2069}d") == "a b c d")
        #expect(IslandNowPlayingParser.text("x\u{0007}y") == "x y")
        #expect(IslandNowPlayingParser.text("a\u{200E}b\u{200F}c\u{061C}d") == "a b c d")
    }

    @Test func crashesRestartWithBoundedBackoffThenGiveUp() async throws {
        let stream = try await working()
        var current = stream
        for (index, wait) in IslandNowPlayingFeed.backoffSeconds.enumerated() {
            current.exit(1)
            await settle { !feed.isRunning && scheduler.pending == 1 }
            #expect(factory.made.count == index + 1)               // no relaunch before the wait
            scheduler.advance(by: wait)
            await settle { factory.made.count == index + 2 && feed.isRunning }
            current = try #require(factory.last)
            current.emitLine(F.full(F.chrome))
            await settle { feed.status == .working }
        }
        current.exit(1)
        await settle { feed.status.isUnavailable }
        scheduler.advance(by: IslandNowPlayingFeed.retrySeconds - 1)
        await drain()
        #expect(factory.made.count == 1 + IslandNowPlayingFeed.backoffSeconds.count)   // gave up, for now
        #expect(feed.launches == factory.made.count && scheduler.pending == 1)          // only the cool-down waits
    }

    @Test func anUnavailableHelperTriesAgainAfterTheCoolDown() async throws {
        var current = try await working()
        for wait in IslandNowPlayingFeed.backoffSeconds {
            current.exit(1)
            await settle { !feed.isRunning && scheduler.pending == 1 }
            scheduler.advance(by: wait)
            await settle { feed.isRunning }
            current = try #require(factory.last)
        }
        current.exit(1)                                            // the third restart failed too
        await settle { feed.status.isUnavailable }
        let before = factory.made.count
        #expect(before == 1 + IslandNowPlayingFeed.backoffSeconds.count && scheduler.pending == 1)
        scheduler.advance(by: IslandNowPlayingFeed.retrySeconds)
        await settle { factory.made.count == before + 1 && feed.isRunning }
        let fresh = try #require(factory.last)
        fresh.emitLine(F.full(F.chrome))
        await settle { feed.status == .working }
        #expect(scheduler.pending == 0 && feed.pendingOneShots == 0)   // working again: nothing scheduled
    }

    @Test func aWakeEndsTheUnavailableCoolDownAtOnce() async throws {
        var current = try await working()
        for wait in IslandNowPlayingFeed.backoffSeconds {
            current.exit(1)
            await settle { !feed.isRunning && scheduler.pending == 1 }
            scheduler.advance(by: wait)
            await settle { feed.isRunning }
            current = try #require(factory.last)
        }
        current.exit(1)
        await settle { feed.status.isUnavailable }
        let before = factory.made.count
        details.setSuspended(true)
        #expect(scheduler.pending == 0)                            // asleep: no cool-down running
        details.setSuspended(false)
        await settle { factory.made.count == before + 1 && feed.isRunning }
        #expect(feed.launches == factory.made.count)
    }

    @Test func aMissingOrUnsignedHelperIsNeverRetriedAndNothingIsScheduled() async throws {
        let fallback = IslandNowPlayingAnySourceTests(missing: true)
        fallback.details.setActive(true)
        await fallback.settle { fallback.feed.status.isUnavailable }
        #expect(fallback.scheduler.pending == 0 && fallback.feed.pendingOneShots == 0)   // the answer is fixed for the session
        fallback.scheduler.advance(by: 3600)
        await fallback.drain()
        #expect(fallback.feed.launches == 1)
    }

    /// Gives up after the full set of restarts; returns the last stream.
    func giveUpAfterRestarts() async throws {
        var current = try await working(F.full(F.spotify))
        for wait in IslandNowPlayingFeed.backoffSeconds {
            current.exit(1)
            await settle { !feed.isRunning && scheduler.pending == 1 }
            scheduler.advance(by: wait)
            await settle { feed.isRunning }
            current = try #require(factory.last)
        }
        current.exit(1)
        await settle { feed.status.isUnavailable }
    }

    @Test func aFailedProbeKeepsTheAppleScriptFallbackOnAndGoesStraightBackToTheCoolDown() async throws {
        runner.result = IslandMusicArtTests.spotifyFields()
        try await giveUpAfterRestarts()
        details.follow(F.spotify)
        #expect(details.usesScripts && details.followed == F.spotify)
        let before = factory.made.count
        scheduler.advance(by: IslandNowPlayingFeed.retrySeconds)                    // the probe starts
        await settle { factory.made.count == before + 1 && feed.isRunning }
        #expect(feed.status.isUnavailable && details.usesScripts && details.followed == F.spotify)   // still on AppleScript
        runner.result = [.text("ok")]
        details.perform(.next, for: F.spotify)
        await settle { runner.calls.contains { $0.script.contains("next track") } }  // a tap goes over AppleScript meanwhile
        factory.last?.exit(1)                                                        // the probe fails: no backoff set
        await settle { !feed.isRunning && scheduler.pending == 1 }
        #expect(feed.status.isUnavailable && details.usesScripts && factory.made.count == before + 1)
        scheduler.advance(by: IslandNowPlayingFeed.retrySeconds)                    // the next cool-down: one more try only
        await settle { factory.made.count == before + 2 && feed.isRunning }
        #expect(details.usesScripts)
    }

    @Test func aProbeThatSucceedsLateSwitchesToTheHelperOnlyAtItsFirstLine() async throws {
        runner.result = IslandMusicArtTests.spotifyFields()
        try await giveUpAfterRestarts()
        details.follow(F.spotify)
        let before = factory.made.count
        scheduler.advance(by: IslandNowPlayingFeed.retrySeconds)
        await settle { factory.made.count == before + 1 && feed.isRunning }
        let probe = try #require(factory.last)
        #expect(details.usesScripts && feed.status.isUnavailable)                   // started, no line yet
        runner.result = [.text("ok")]
        details.perform(.next, for: F.spotify)
        await settle { runner.calls.contains { $0.script.contains("next track") } }
        #expect(details.usesScripts)
        probe.emitLine(F.full(F.spotify))                                            // the first line
        await settle { feed.status == .working }
        #expect(!details.usesScripts && details.followed == nil)                    // now the live helper
    }

    @Test func aSilentStartIsEndedAndCountsAsAFailedRun() async throws {
        details.setActive(true)
        await settle { feed.isRunning }
        let stream = try #require(factory.last)
        scheduler.advance(by: IslandNowPlayingFeed.startupSeconds)
        #expect(stream.terminated == 1 && feed.status == .starting && scheduler.pending == 1)
    }

    @Test func aMissingOrUnsignedHelperFallsBackToAppleScriptSilently() async throws {
        let fallback = IslandNowPlayingAnySourceTests(missing: true)
        fallback.runner.result = IslandMusicArtTests.spotifyFields()
        fallback.details.setActive(true)
        await fallback.settle { fallback.feed.status.isUnavailable }
        #expect(fallback.factory.made.isEmpty)
        fallback.details.follow(F.spotify)
        await fallback.settle { fallback.details.detail(for: F.spotify)?.title == "Song" }
        #expect(fallback.details.controls(for: F.spotify) == IslandMediaControl.ordered)   // AppleScript buttons
        #expect(fallback.details.controls(for: F.chrome).isEmpty)                          // others: none
        #expect(fallback.sender.sent.isEmpty)
    }

    @Test func whileTheSystemRouteWorksSpotifyIsNeverAskedOverAppleScript() async throws {
        _ = try await working(F.full(F.spotify))
        details.follow(F.spotify)
        await drain()
        #expect(runner.calls.isEmpty && permission.calls.isEmpty)
        #expect(details.detail(for: F.spotify)?.title == "Track One")
    }

    @Test func aStreamThatDiesSwitchesToTheFallbackAndBack() async throws {
        runner.result = IslandMusicArtTests.spotifyFields()
        let stream = try await working(F.full(F.spotify))
        details.follow(F.spotify)
        #expect(details.followed == nil)
        stream.exit(1)
        await settle { feed.status == .starting && scheduler.pending == 1 }
        // While it restarts the system route is not working: the last details are dropped, and
        // AppleScript waits (it only takes over once the feed is unavailable).
        #expect(details.system == nil && details.followed == nil)
        for wait in IslandNowPlayingFeed.backoffSeconds {
            scheduler.advance(by: wait)
            await settle { feed.isRunning }
            try #require(factory.last).exit(1)
            await settle { !feed.isRunning }
        }
        await settle { feed.status.isUnavailable && details.followed == F.spotify }
        await settle { details.detail(for: F.spotify)?.title == "Song" }
    }

    // MARK: The live helper's rules (pure parts; nothing is started)

    @Test func theChildGetsOnlyAnAllowlistedEnvironmentAndFixedArguments() {
        #expect(IslandAdapterPaths.environment == ["PATH": "/usr/bin:/bin"])
        #expect(IslandAdapterPaths.perl.path == "/usr/bin/perl")
        let paths = IslandAdapterPaths(app: URL(fileURLWithPath: "/Applications/x.app"),
                                       script: URL(fileURLWithPath: "/Applications/x.app/Contents/Resources/s.pl"),
                                       framework: URL(fileURLWithPath: "/Applications/x.app/Contents/Frameworks/F.framework"))
        #expect(paths.arguments(IslandAdapterPaths.streamArguments)
                == ["/Applications/x.app/Contents/Resources/s.pl", "/Applications/x.app/Contents/Frameworks/F.framework",
                    "stream", "--debounce=100", "--micros"])
        let process = paths.process(IslandAdapterPaths.sendArguments(.play))
        #expect(process.environment == IslandAdapterPaths.environment)
        #expect(process.executableURL?.path == "/usr/bin/perl" && process.currentDirectoryURL?.path == "/")
        #expect((process.standardInput as? FileHandle)?.fileDescriptor == FileHandle.nullDevice.fileDescriptor)
        #expect((process.standardError as? FileHandle)?.fileDescriptor == FileHandle.nullDevice.fileDescriptor)
        #expect(!process.isRunning)
    }

    @Test func theHelperIsOnlyTakenFromAnAppBundle() {
        #expect(IslandAdapterPaths.locate(app: Bundle.main.bundleURL) == nil)                 // the test runner
        #expect(IslandAdapterPaths.locate(app: URL(fileURLWithPath: "/tmp/none.app")) == nil)  // nothing there
        #expect(IslandAdapterPaths.locate(
            app: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/qalm.app")) == nil)
    }

    @Test func staleChildrenAreRecognizedOnlyByTheirExactScript() {
        let script = "/Applications/qalm.app/Contents/Resources/mediaremote-adapter.pl"
        var buffer = Data()
        var argc = Int32(4).littleEndian
        buffer.append(Data(bytes: &argc, count: 4))
        for part in ["/usr/bin/perl", "", "", "/usr/bin/perl", script, "/Applications/qalm.app/Contents/Frameworks/M.framework",
                     "stream"] {
            buffer.append(Data(part.utf8))
            buffer.append(0)
        }
        let argv = IslandAdapterPaths.arguments(procArgs: buffer)
        #expect(argv == ["/usr/bin/perl", script, "/Applications/qalm.app/Contents/Frameworks/M.framework", "stream"])
        #expect(IslandAdapterPaths.isAdapterCommand(argv, script: script))
        #expect(!IslandAdapterPaths.isAdapterCommand(argv, script: "/Other.app/Contents/Resources/mediaremote-adapter.pl"))
        #expect(!IslandAdapterPaths.isAdapterCommand(["/bin/zsh", script], script: script))
        #expect(IslandAdapterPaths.arguments(procArgs: Data([1, 2])) == [])
        #expect(IslandAdapterPaths.arguments(procArgs: Data([9, 0, 0, 0, 65])) == [])
    }

    @Test func testsNeverStartTheRealHelper() async throws {
        let before = IslandAdapterCommandSender.sends.withLock { $0 }
        // The real sender in a test run: the runner is no app bundle, so the check fails and
        // nothing is started (no perl).
        #expect(IslandAdapterPaths.locate(app: Bundle.main.bundleURL) == nil)
        let result = await IslandAdapterCommandSender().send(.command(.togglePlayPause))
        #expect(result == .unusable)
        #expect(await IslandAdapterPaths.makeLiveStream() == nil)
        // And the details under test use the fake.
        _ = try await working()
        details.perform(.next, for: F.chrome)
        await settle { sender.sent.count == 1 }
        #expect(IslandAdapterCommandSender.sends.withLock { $0 } == before)
    }

    // MARK: G1 and G4: the transport buttons

    @Test func playAndPauseMorphAndEveryButtonIsLabeledAndBigEnough() {
        typealias B = IslandTransportButton
        #expect(B.symbol(.playPause, playing: true) == "pause.fill" && B.symbol(.playPause, playing: false) == "play.fill")
        #expect(B.symbol(.previous, playing: true) == "backward.fill" && B.symbol(.next, playing: false) == "forward.fill")
        #expect(B.label(.playPause, playing: true) == "Pause" && B.label(.playPause, playing: false) == "Play")
        #expect(B.label(.previous, playing: true) == "Previous track" && B.label(.next, playing: true) == "Next track")
        #expect(B.hitSide >= 28)
        // Pressed: smaller and dimmer; under Reduce Motion only dimmer (nothing moves).
        #expect(IslandPressStyle.scale(pressed: true, reduceMotion: false) < 1)
        #expect(IslandPressStyle.scale(pressed: true, reduceMotion: true) == 1)
        #expect(IslandPressStyle.scale(pressed: false, reduceMotion: false) == 1)
        #expect(IslandPressStyle.opacity(pressed: true) < 1 && IslandPressStyle.opacity(pressed: false) == 1)
    }

    @Test func theMorphFollowsTheOptimisticFlipForAnySource() async throws {
        _ = try await working(F.full(F.chrome))
        #expect(IslandTransportButton.symbol(.playPause, playing: details.isPlaying(F.chrome) ?? false) == "pause.fill")
        details.perform(.playPause, for: F.chrome)
        #expect(IslandTransportButton.symbol(.playPause, playing: details.isPlaying(F.chrome) ?? false) == "play.fill")
    }

    @Test func theCardDrawsItsOwnControlsOnlyForTheMusicTransport() {
        let transport = [IslandQuickAction(id: IslandContentModel.playPauseActionID, title: "Pause", symbol: "pause.fill") {}]
        #expect(IslandContentModel.isTransportOnly(transport))
        let mixed = transport + [IslandQuickAction(id: "island.meter.allow", title: "Allow", symbol: nil) {}]
        #expect(!IslandContentModel.isTransportOnly(mixed))
        #expect(!IslandContentModel.isTransportOnly([]))
    }

    // MARK: G2: track changes

    @Test func aTrackChangeKeepsTheOldCoverUntilTheNewOneIsReadySoNothingFlashes() async throws {
        let stream = try await working(F.full(F.chrome, artwork: F.artwork(r: 0.9, g: 0.1, b: 0.1)))
        await settle { details.systemArt != nil }
        let first = try #require(details.systemArt)
        stream.emitLine(F.full(F.chrome, title: "Track Two", artwork: F.artwork(r: 0.1, g: 0.1, b: 0.9)))
        await settle { details.system?.title == "Track Two" }
        #expect(details.systemArt != nil)                         // never empty between covers
        await settle { details.systemArt?.key != first.key }
        let second = try #require(details.systemArt)
        #expect(IslandCoverSwap.crossFades(from: first, to: second))   // one cross-fade
        #expect(try #require(second.tint).b > #require(first.tint).b)                   // the bars take the new color
    }

    @Test func theCardTitleIsTheTrackAndScrollsOnlyWhenTruncated() {
        let detail = IslandNowPlayingDetails.Detail(bundleID: F.chrome, title: "Track One", artist: "Artist A", state: .playing)
        #expect(IslandMusicCardText.title(detail: detail, app: "Google Chrome") == "Track One")
        #expect(IslandMusicCardText.subtitle(detail: detail, app: "Google Chrome", fallback: "Playing") == "Artist A · Google Chrome")
        #expect(IslandMusicCardText.title(detail: nil, app: "Google Chrome") == "Google Chrome")
        #expect(IslandMusicCardText.subtitle(detail: nil, app: "Google Chrome", fallback: "Playing") == "Playing")
        #expect(!IslandMarqueeText.scrolls(overflow: IslandMarqueeText.overflow(textWidth: 80, available: 120), reduceMotion: false))
        #expect(IslandMarqueeText.scrolls(overflow: IslandMarqueeText.overflow(textWidth: 300, available: 120), reduceMotion: false))
        #expect(!IslandMarqueeText.scrolls(overflow: 180, reduceMotion: true))    // Reduce Motion: truncated, still
    }

    // MARK: G3: progress and seeking

    @Test func progressShowsElapsedAndRemainingInClockDigits() {
        #expect(IslandMusicProgress.clock(7) == "0:07" && IslandMusicProgress.clock(205.9) == "3:25")
        #expect(IslandMusicProgress.clock(3723) == "1:02:03")
        #expect(IslandMusicProgress.clock(.nan) == "0:00" && IslandMusicProgress.clock(-4) == "0:00")
        let p = IslandMusicProgress(elapsed: 12, duration: 215, playing: true, seekable: false)
        #expect(p.elapsedText == "0:12" && p.remainingText == "-3:23")
        #expect(abs(p.fraction - 12.0 / 215) < 1e-9)
        #expect(IslandMusicProgress(elapsed: 5, duration: 0, playing: false, seekable: false).fraction == 0)
        #expect(IslandProgressBar.fraction(x: -5, width: 100) == 0 && IslandProgressBar.fraction(x: 150, width: 100) == 1)
        #expect(IslandProgressBar.fraction(x: 25, width: 100) == 0.25 && IslandProgressBar.fraction(x: 25, width: 0) == 0)
    }

    @Test func elapsedIsExtrapolatedLocallyWithNoTimer() async throws {
        _ = try await working(F.full(F.chrome))
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)
        let start = try #require(details.progress(for: F.chrome, at: t0))
        let later = try #require(details.progress(for: F.chrome, at: t0.addingTimeInterval(30)))
        #expect(later.elapsed - start.elapsed == 30)
        #expect(scheduler.pending == 0 && feed.pendingOneShots == 0)   // the card's TimelineView ticks, not the model
        #expect(details.progress(for: F.spotify, at: t0) == nil)       // another app: no bar
    }

    @Test func seekingIsOfferedOnlyWhereThePlayerAllowsIt() async throws {
        let stream = try await working(F.full(F.chrome, commands: [0, 1, 4, 5]))
        #expect(!details.canSeek(F.chrome))
        #expect(details.progress(for: F.chrome, at: Date())?.seekable == false)
        details.seek(F.chrome, toFraction: 0.5)
        await drain()
        #expect(sender.seeks.isEmpty)
        stream.emitLine(F.diff(["supportedCommands": [0, 1, 24].map { ["id": $0, "enabled": true] }]))
        await settle { details.canSeek(F.chrome) }
        stream.emitLine(F.diff(["durationMicros": NSNull()]))
        await settle { details.system?.duration == nil }
        #expect(!details.canSeek(F.chrome))                          // no duration: nothing to seek in
    }

    @Test func aSeekMovesTheBarAtOnceAndThePlayerConfirmsIt() async throws {
        let stream = try await working(F.full(F.chrome, playing: false, commands: [0, 1, 24]))
        details.seek(F.chrome, toFraction: 0.5)
        #expect(details.progress(for: F.chrome, at: Date())?.elapsed == 107.5)     // at once
        await settle { sender.seeks == [107_500_000] }
        #expect(IslandMediaRequest.seek(micros: 107_500_000).arguments == ["seek", "107500000"])
        #expect(IslandMediaRequest.seek(micros: -9).arguments == ["seek", "0"])
        stream.emitLine(F.diff(["elapsedTimeMicros": 108_000_000, "timestampEpochMicros": 1_765_000_001_000_000]))
        await settle { details.pendingSeek == nil }
        #expect(details.progress(for: F.chrome, at: Date())?.elapsed == 108)
        details.seek(F.chrome, toFraction: .nan)                    // refused
        details.seek(F.chrome, toFraction: 7)                       // clamped to the end
        await settle { sender.seeks.count == 2 }
        #expect(sender.seeks.last == 215_000_000)
    }

    @Test func aRefusedSeekSnapsBackAndThreeInARowStopOfferingSeeks() async throws {
        _ = try await working(F.full(F.chrome, playing: false, commands: [0, 1, 4, 24]))
        sender.result = false
        for n in 1...3 {
            details.seek(F.chrome, toFraction: 0.9)
            await settle { sender.seeks.count == n }
            await drain()
            #expect(details.pendingSeek == nil && details.progress(for: F.chrome, at: Date())?.elapsed == 12)
            #expect(details.canSeek(F.chrome) == (n < 3))
        }
        #expect(details.seekFailed && !details.sendFailed)
        #expect(details.controls(for: F.chrome) == [.playPause, .next])   // the buttons stay
    }

    @Test func anUnconfirmedSeekFallsBackToThePlayersPositionAfterTheTimeout() async throws {
        _ = try await working(F.full(F.chrome, playing: false, commands: [24]))
        details.seek(F.chrome, toFraction: 0.25)
        await settle { sender.seeks.count == 1 }
        scheduler.advance(by: IslandNowPlayingDetails.optimisticSeconds)
        #expect(details.pendingSeek == nil && details.progress(for: F.chrome, at: Date())?.elapsed == 12)
    }

    // MARK: H5: the media scenarios

    @Test func noPlayerShowsNothingAndOffersNothing() async throws {
        details.setActive(true)
        await settle { feed.isRunning }
        try #require(factory.last).emitLine(F.nothing)
        await settle { feed.status == .working }
        #expect(details.system == nil && details.detail(for: F.chrome) == nil)
        #expect(details.controls(for: F.chrome).isEmpty && details.progress(for: F.chrome, at: Date()) == nil)
        #expect(runner.calls.isEmpty && sender.requests.isEmpty)
    }

    @Test func spotifyAndMusicComeThroughTheSystemRouteLikeAnyApp() async throws {
        let stream = try await working(F.full(F.spotify, title: "Track One"))
        #expect(details.detail(for: F.spotify)?.title == "Track One")
        stream.emitLine(F.full("com.apple.Music", title: "Track Two", commands: [2, 4, 5]))
        await settle { details.system?.bundleID == "com.apple.Music" }
        #expect(details.detail(for: "com.apple.Music")?.title == "Track Two")
        #expect(details.detail(for: F.spotify) == nil)
        #expect(details.controls(for: "com.apple.Music") == IslandMediaControl.ordered)
        details.perform(.playPause, for: "com.apple.Music")
        await settle { sender.sent == [.togglePlayPause] }      // only toggle listed: toggle is sent
        #expect(runner.calls.isEmpty)
    }

    @Test func browserAudioInChromeAndSafariGetsTheTrack() async throws {
        details.isWebHost = { $0 == "com.apple.Safari" }
        let stream = try await working(F.full(F.chrome, title: "Video Title"))
        #expect(details.detail(for: F.chrome)?.title == "Video Title")
        stream.emitLine(F.full("com.apple.WebKit.GPU", title: "Clip", parent: "com.apple.Safari"))
        await settle { details.system?.title == "Clip" }
        let web = try #require(details.detail(for: IslandMediaSource.webAudioID))
        #expect(web.bundleID == "com.apple.Safari" && web.title == "Clip")
    }

    @Test func aPlayerThatIsNotInstalledStillShowsWhatTheSystemKnows() async throws {
        // An app with no AppleScript adapter and no icon on this Mac: title, artist, its buttons.
        _ = try await working(F.full(F.player, commands: [2]))
        let detail = try #require(details.detail(for: F.player))
        #expect(detail.title == "Track One" && detail.art == nil)
        #expect(details.controls(for: F.player) == [.playPause])
        #expect(!IslandMusicCover.canDraw(bundleID: F.player, art: nil))     // no cover, no icon: no square
    }

    @Test func aPlayerQuittingMidTrackClearsEverythingIncludingAPendingPress() async throws {
        let stream = try await working(F.full(F.chrome, commands: [0, 1, 24]))
        sender.hold = true
        details.perform(.playPause, for: F.chrome)
        #expect(details.optimistic != nil)
        stream.emitLine(F.nothing)                                  // the player quit
        await settle { details.system == nil }
        #expect(details.optimistic == nil && details.detail(for: F.chrome) == nil)
        #expect(details.controls(for: F.chrome).isEmpty && details.progress(for: F.chrome, at: Date()) == nil)
        sender.release()
        await drain()
        #expect(details.optimistic == nil)
    }

    @Test func adsAndPodcastsWithoutArtShowTheAppIconAndNoBrokenCover() async throws {
        let stream = try await working(F.full(F.spotify, artwork: F.artwork(r: 0.2, g: 0.8, b: 0.2)))
        await settle { details.systemArt != nil }
        stream.emitLine(F.full(F.spotify, title: "Advertisement", artist: "", commands: [2]))   // no art, no artist
        await settle { details.systemArt == nil }
        let detail = try #require(details.detail(for: F.spotify))
        #expect(detail.title == "Advertisement" && detail.artist == nil && detail.art == nil)
        #expect(IslandMusicCardText.subtitle(detail: detail, app: "Spotify", fallback: nil) == "Spotify")
        #expect(details.controls(for: F.spotify) == [.playPause])            // ads: no skipping
        // A podcast episode with no duration: no progress bar.
        stream.emitLine(F.diff(["durationMicros": NSNull()]))
        await settle { details.system?.duration == nil }
        #expect(details.progress(for: F.spotify, at: Date()) == nil)
    }

    @Test func veryLongTitlesAreCappedAndScroll() async throws {
        let long = String(repeating: "Long title words ", count: 60)
        _ = try await working(F.full(F.chrome, title: long))
        let title = try #require(details.detail(for: F.chrome)?.title)
        #expect(title.count <= IslandNowPlayingParser.maxTextLength)
        let width = IslandText.width(title, size: 13, weight: .semibold)
        #expect(IslandMarqueeText.scrolls(overflow: IslandMarqueeText.overflow(textWidth: width, available: 200),
                                          reduceMotion: false))
    }

    @Test func nonLatinTitlesArriveIntact() async throws {
        let titles = ["日本語のタイトル", "عنوان الأغنية", "Заголовок песни", "गीत का शीर्षक", "제목 🎵 ü"]
        let stream = try await working(F.full(F.chrome, title: titles[0]))
        for title in titles {
            stream.emitLine(F.full(F.chrome, title: title, artist: title))
            await settle { details.system?.title == title && details.system?.artist == title }
            #expect(details.detail(for: F.chrome)?.title == title && details.detail(for: F.chrome)?.artist == title)
        }
        // Capped by characters, never mid-character.
        let wide = String(repeating: "界", count: 400)
        stream.emitLine(F.full(F.chrome, title: wide))
        await settle { details.system?.title?.hasPrefix("界") == true }
        #expect(details.system?.title == String(repeating: "界", count: IslandNowPlayingParser.maxTextLength))
    }
}
