import AppKit
import Foundation
import ImageIO
import QalmCore
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import QalmIsland

// MARK: - Fakes (no AppleScript, no network, no TCC)

/// Answers every script with `outcome`; records each script and whether it ran on the main thread.
final class FakeScriptRunner: IslandScriptRunning {
    struct Call: Sendable { var script: String; var bundleID: String; var onMain: Bool }
    private let state = Mutex<(outcome: IslandScriptOutcome, calls: [Call])>((.failed, []))

    var outcome: IslandScriptOutcome {
        get { state.withLock { $0.outcome } }
        set { state.withLock { $0.outcome = newValue } }
    }
    /// The script's fields (nil: a failed read, a timeout).
    var result: [IslandScriptField]? {
        get { if case .fields(let f) = outcome { f } else { nil } }
        set { outcome = newValue.map { .fields($0) } ?? .failed }
    }
    var calls: [Call] { state.withLock { $0.calls } }

    func run(_ source: String, bundleID: String) async -> IslandScriptOutcome {
        let onMain = pthread_main_np() != 0
        return state.withLock { s in
            s.calls.append(Call(script: source, bundleID: bundleID, onMain: onMain))
            return s.outcome
        }
    }
}

final class FakePermission: IslandAutomationPermission {
    struct Call: Sendable, Equatable { var bundleID: String; var ask: Bool; var onMain: Bool }
    private let state = Mutex<(status: IslandAutomationStatus, calls: [Call])>((.granted, []))

    init(_ status: IslandAutomationStatus = .granted) { state.withLock { $0.status = status } }

    var status: IslandAutomationStatus {
        get { state.withLock { $0.status } }
        set { state.withLock { $0.status = newValue } }
    }
    var calls: [Call] { state.withLock { $0.calls } }

    func determine(bundleID: String, ask: Bool) async -> IslandAutomationStatus {
        let onMain = pthread_main_np() != 0
        return state.withLock { s in
            s.calls.append(Call(bundleID: bundleID, ask: ask, onMain: onMain))
            return s.status
        }
    }
}

@MainActor final class FakePlayerNotifications: IslandPlayerNotifying {
    private var handlers: [Notification.Name: [Int: @MainActor @Sendable (String?) -> Void]] = [:]
    private var next = 0

    func observe(_ name: Notification.Name, _ handler: @escaping @MainActor @Sendable (String?) -> Void) -> ObservationToken {
        next += 1
        let id = next
        handlers[name, default: [:]][id] = handler
        // Removed at once when cancelled on the main thread (the details drop their token there),
        // so a test never waits for the removal.
        return ObservationToken { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { _ = self?.handlers[name]?.removeValue(forKey: id) }
            } else {
                Task { @MainActor in self?.handlers[name]?.removeValue(forKey: id) }
            }
        }
    }

    /// Names observed now.
    var observed: Set<Notification.Name> { Set(handlers.filter { !$0.value.isEmpty }.keys) }

    func post(_ name: Notification.Name, state: String? = nil) { handlers[name]?.values.forEach { $0(state) } }
}

/// A clock the tests move by hand.
@MainActor final class TestClock { var now = Date(timeIntervalSinceReferenceDate: 0) }

/// Serves image bytes per URL; records every fetch.
final class FakeArtworkFetcher: IslandArtworkFetching {
    struct Unavailable: Error {}
    private struct State {
        var bodies: [String: Data] = [:]
        var fetched: [String] = []
        var onMain: [Bool] = []
        var held: Set<String> = []
        var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    }
    private let state = Mutex(State())
    /// Held fetches are parked here: they wait for the test, so they never keep a wait going.
    let work: IslandPendingWork?

    init(work: IslandPendingWork? = nil) { self.work = work }

    /// `held`: the fetch waits until `release(_:)`, a slow network that no clock can outrun.
    func serve(_ url: String, _ data: Data, held: Bool = false) {
        state.withLock { $0.bodies[url] = data; if held { $0.held.insert(url) } }
    }
    func release(_ url: String) {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.held.remove(url)
            return s.waiting.removeValue(forKey: url) ?? []
        }
        for waiter in waiters {
            work?.unpark()                // in flight again from now, until its load lands
            waiter.resume()
        }
    }
    var fetched: [String] { state.withLock { $0.fetched } }
    var fetchedOnMain: [Bool] { state.withLock { $0.onMain } }

    func fetch(_ url: URL, maxBytes: Int, hosts: Set<String>?) async throws -> Data {
        let onMain = pthread_main_np() != 0
        let key = url.absoluteString
        let body: Data? = state.withLock { s in
            s.fetched.append(key)
            s.onMain.append(onMain)
            return s.bodies[key]
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let held = state.withLock { s -> Bool in
                guard s.held.contains(key) else { return false }
                s.waiting[key, default: []].append(continuation)
                work?.park()
                return true
            }
            if !held { continuation.resume() }
        }
        guard let body else { throw Unavailable() }
        return body
    }
}

// MARK: - Tests

/// The music face's optional richer details (user requirement 2): a Spotify or Music adapter adds
/// the track's cover in the left wing and tints the bars from it; every other player, and any
/// player without Automation permission, keeps the generic face (icon, icon tint).
// A backstop only: the waits are deterministic (`IslandPendingWork`) and never end on a clock.
// Swift Testing times a test from its start, which in the full parallel run includes queueing
// behind every other main-actor suite (about 70 s here), so the limit sits well above that.
@MainActor @Suite(.timeLimit(.minutes(5))) struct IslandMusicArtTests {
    static let spotify = "com.spotify.client"
    static let music = "com.apple.Music"
    static let artURL = "https://i.scdn.co/image/ab67616d00004851aaaa"
    static let otherArtURL = "https://i.scdn.co/image/ab67616d00004851bbbb"
    static let spotifyChange = Notification.Name("com.spotify.client.PlaybackStateChanged")
    static let musicChange = Notification.Name("com.apple.Music.playerInfo")

    let runner = FakeScriptRunner()
    let permission = FakePermission()
    let notifications = FakePlayerNotifications()
    let work = IslandPendingWork()
    let fetcher: FakeArtworkFetcher
    let details: IslandNowPlayingDetails

    init() {
        fetcher = FakeArtworkFetcher(work: work)
        details = IslandNowPlayingDetails(adapters: [SpotifyAdapter(), MusicAdapter()], runner: runner,
                                          permission: permission, notifications: notifications, fetcher: fetcher,
                                          work: work)
    }

    /// A small solid-color PNG.
    nonisolated static func png(r: Double, g: Double, b: Double, side: Int = 16, width: Int? = nil, height: Int? = nil) -> Data {
        let context = CGContext(data: nil, width: width ?? side, height: height ?? side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width ?? side, height: height ?? side))
        let image = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static func spotifyFields(_ state: String = "playing", title: String = "Song", artist: String = "Artist",
                              url: String = artURL) -> [IslandScriptField] {
        [.text(state), .text(title), .text(artist), .text(url)]
    }

    /// Waits until `condition` holds or nothing the details started is still in flight (the reads,
    /// fetches and decodes run off the main thread and hop back to it). No clock: however busy the
    /// machine or the main thread, it returns exactly when the work has landed, and a condition
    /// still false then fails the expectation that follows.
    func settle(_ condition: @MainActor () -> Bool) async {
        await IslandMusicArtTests.settle(work, condition)
    }

    /// Lets all pending work finish (for a negative check): returns once nothing is in flight.
    func drain() async { await settle { false } }

    static func settle(_ work: IslandPendingWork, _ condition: @MainActor () -> Bool) async {
        while !condition() {
            let version = work.version
            if work.isQuiet { return }
            await work.changed(since: version)
        }
    }

    // MARK: Art → cover and tint

    @Test func spotifyArtBecomesTheCoverAndTintsTheBars() async throws {
        runner.result = Self.spotifyFields()
        fetcher.serve(Self.artURL, Self.png(r: 0.9, g: 0.1, b: 0.2))
        details.follow(Self.spotify)
        await settle { details.detail?.art != nil }
        let detail = try #require(details.detail(for: Self.spotify))
        #expect(detail.title == "Song" && detail.artist == "Artist" && detail.state == .playing)
        let art = try #require(detail.art)
        #expect(art.key == Self.artURL)
        #expect(max(art.image.width, art.image.height) <= IslandArtworkLoader.pixelSide)
        let tint = try #require(art.tint)
        #expect(tint.r > 0.6 && tint.g < 0.4)                      // red art, red bars
        #expect(IslandMusicTint.resolve(art: tint, icon: nil, accent: nil).source == .art)
        let color = try #require(IslandMusicTint.color(for: Self.spotify, art: tint).usingColorSpace(.sRGB))
        let rgb = IslandMusicTint.RGB(r: Double(color.redComponent), g: Double(color.greenComponent),
                                      b: Double(color.blueComponent))
        #expect(IslandMusicTint.contrastOnBlack(rgb) >= IslandMusicTint.minimumContrast)
        #expect(IslandMusicCover.canDraw(bundleID: Self.spotify, art: art))
        // Only for its own app's face.
        #expect(details.detail(for: Self.music) == nil)
        #expect(details.detail(for: nil) == nil)
    }

    @Test func aDarkCoverIsLiftedToReadOnBlack() throws {
        let art = try #require(IslandArtworkLoader.decode(Self.png(r: 0.15, g: 0.02, b: 0.3), key: "k"))
        let tint = try #require(art.tint)
        let resolved = IslandMusicTint.resolve(art: tint, icon: nil, accent: nil).color
        #expect(IslandMusicTint.contrastOnBlack(resolved) >= IslandMusicTint.minimumContrast)
    }

    @Test func aGreyCoverLeavesTheTintToTheAppIcon() throws {
        let art = try #require(IslandArtworkLoader.decode(Self.png(r: 0.5, g: 0.5, b: 0.5), key: "grey"))
        #expect(art.tint == nil)
        let green = IslandMusicTint.RGB(r: 0.12, g: 0.84, b: 0.38)
        #expect(IslandMusicTint.resolve(art: art.tint, icon: green, accent: nil).source == .icon)
    }

    @Test func musicHandsOverArtworkBytesOnlyForANewTrack() async throws {
        runner.result = [.text("playing"), .text("Tune"), .text("Band"), .text("ABCDEF0123456789"),
                         .data(Self.png(r: 0.1, g: 0.3, b: 0.95))]
        details.follow(Self.music)
        await settle { details.detail?.art != nil }
        let art = try #require(details.detail?.art)
        #expect(art.key == MusicAdapter.key("ABCDEF0123456789"))
        #expect(fetcher.fetched.isEmpty)                           // bytes, not a fetch
        // The next read tells the script which cover it already has, and the cover stays.
        runner.result = [.text("paused"), .text("Tune"), .text("Band"), .text("ABCDEF0123456789"), .text("")]
        notifications.post(Self.musicChange)
        await settle { details.detail?.state == .paused }
        #expect(runner.calls.last?.script.contains("if p is not \"ABCDEF0123456789\" then") == true)
        #expect(details.detail?.art?.key == art.key)
    }

    // MARK: Fallbacks

    @Test func deniedPermissionKeepsTheGenericFaceAndNeverAsksAgain() async {
        permission.status = .denied
        runner.result = Self.spotifyFields()
        details.follow(Self.spotify)
        await settle { details.reads >= 1 }
        #expect(permission.calls == [.init(bundleID: Self.spotify, ask: true, onMain: false)])
        #expect(runner.calls.isEmpty)                              // no Apple event without permission
        #expect(details.detail == nil)
        // Player notifications keep coming: still nothing asked or sent.
        notifications.post(Self.spotifyChange)
        await settle { details.reads >= 2 }
        #expect(permission.calls.count == 1)
        #expect(runner.calls.isEmpty)
        // Shown again later: the status is read, never prompted for.
        details.follow(nil)
        details.follow(Self.spotify)
        await settle { details.reads >= 3 }
        #expect(permission.calls.map(\.ask) == [true, false])
        #expect(runner.calls.isEmpty)
        // The user allowed it in System Settings meanwhile: the next showing uses it, unprompted.
        permission.status = .granted
        details.follow(nil)
        details.follow(Self.spotify)
        await settle { details.detail != nil }
        #expect(permission.calls.map(\.ask) == [true, false, false])
        #expect(details.detail?.title == "Song")
    }

    @Test func undeterminedPermissionDegradesLikeADenial() async {
        permission.status = .undetermined
        details.follow(Self.spotify)
        await settle { details.reads >= 1 }
        #expect(details.detail == nil)
        #expect(runner.calls.isEmpty)
        // No answer yet (the player was not running, say): the one ask is not used up.
        details.follow(nil)
        details.follow(Self.spotify)
        await settle { details.reads >= 2 }
        #expect(permission.calls.map(\.ask) == [true, true])
        #expect(details.asked.isEmpty)
    }

    @Test func aStoppedNotificationClearsWithoutAnAppleEvent() async {
        runner.result = Self.spotifyFields(url: "")
        details.follow(Self.spotify)
        await settle { details.detail != nil }
        let runs = runner.calls.count
        notifications.post(Self.spotifyChange, state: "Stopped")   // also posted while Spotify quits
        #expect(details.detail == nil)
        await drain()
        #expect(runner.calls.count == runs)                       // a script now could relaunch it
        notifications.post(Self.spotifyChange, state: "Playing")
        await settle { details.detail != nil }
        #expect(runner.calls.count == runs + 1)
    }

    @Test func noArtworkKeepsTheAppIconAndItsTint() async throws {
        runner.result = Self.spotifyFields(url: "")
        details.follow(Self.spotify)
        await settle { details.detail != nil }
        let detail = try #require(details.detail)
        #expect(detail.title == "Song")
        #expect(detail.art == nil)
        #expect(fetcher.fetched.isEmpty)
        let green = IslandMusicTint.RGB(r: 0.12, g: 0.84, b: 0.38)
        #expect(IslandMusicTint.resolve(art: detail.art?.tint, icon: green, accent: nil).source == .icon)
    }

    @Test func aFailedFetchKeepsTheIconAndOnlyAStopOrARefusalClearsTheDetails() async throws {
        runner.result = Self.spotifyFields()                       // the fetcher serves nothing
        details.follow(Self.spotify)
        await settle { details.artLoads >= 1 }
        #expect(fetcher.fetched == [Self.artURL])
        #expect(details.detail?.title == "Song")
        #expect(details.detail?.art == nil)
        // A cover that failed is not fetched again on every play, pause or seek.
        notifications.post(Self.spotifyChange)
        await settle { details.reads >= 2 }
        await drain()
        #expect(fetcher.fetched == [Self.artURL])
        // A read that fails (a timeout, a glitch) keeps the last details.
        runner.outcome = .failed
        notifications.post(Self.spotifyChange)
        await settle { details.reads >= 3 }
        #expect(details.detail?.title == "Song")
        runner.result = [.text("weird")]                           // unparseable: kept too
        notifications.post(Self.spotifyChange)
        await settle { details.reads >= 4 }
        #expect(details.detail?.title == "Song")
        // Not running when checked (it quit): cleared, as an explicit stop.
        runner.outcome = .notRunning
        notifications.post(Self.spotifyChange)
        await settle { details.reads >= 5 }
        #expect(details.detail == nil)
        runner.result = Self.spotifyFields(url: "")
        notifications.post(Self.spotifyChange)
        await settle { details.detail != nil }
        runner.result = []                                         // the script's own "not running"
        notifications.post(Self.spotifyChange)
        await settle { details.detail == nil }
        #expect(details.detail == nil)
    }

    @Test func aFailedCoverIsTriedOnceMoreAfterAMinuteForTheSameTrack() async throws {
        let clock = TestClock()
        details.now = { clock.now }
        runner.result = Self.spotifyFields()                       // the fetcher serves nothing yet
        details.follow(Self.spotify)
        await settle { details.artLoads >= 1 }
        #expect(fetcher.fetched == [Self.artURL])
        #expect(details.detail?.art == nil)
        clock.now += IslandNowPlayingDetails.failedRetrySeconds - 1    // not yet: no fetch
        notifications.post(Self.spotifyChange)
        await settle { details.reads >= 2 }
        await drain()
        #expect(fetcher.fetched == [Self.artURL])
        clock.now += 1                                                 // a minute on: the same track retries
        fetcher.serve(Self.artURL, Self.png(r: 0.9, g: 0.1, b: 0.2))
        notifications.post(Self.spotifyChange)
        await settle { details.detail?.art != nil }
        #expect(fetcher.fetched == [Self.artURL, Self.artURL])
        #expect(details.detail?.art?.key == Self.artURL)
        clock.now += 3600                                              // a cover that landed is never refetched
        notifications.post(Self.spotifyChange)
        await settle { details.reads >= 4 }
        await drain()
        #expect(fetcher.fetched == [Self.artURL, Self.artURL])
        #expect(details.detail?.art?.key == Self.artURL)
    }

    @Test func musicSendsAFailedCoverAgainAfterAMinute() async throws {
        let clock = TestClock()
        details.now = { clock.now }
        let id = "ABCDEF0123456789"
        runner.result = [.text("playing"), .text("Tune"), .text("Band"), .text(id), .data(Data("junk".utf8))]
        details.follow(Self.music)
        await settle { details.artLoads >= 1 }
        #expect(details.detail?.art == nil)                        // not an image: the icon
        runner.result = [.text("playing"), .text("Tune"), .text("Band"), .text(id), .text("")]
        notifications.post(Self.musicChange)
        await settle { details.reads >= 2 }
        #expect(runner.calls.last?.script.contains("if p is not \"\(id)\" then") == true)   // not sent again yet
        clock.now += IslandNowPlayingDetails.failedRetrySeconds
        runner.result = [.text("playing"), .text("Tune"), .text("Band"), .text(id), .data(Self.png(r: 0.1, g: 0.3, b: 0.95))]
        notifications.post(Self.musicChange)
        await settle { details.detail?.art != nil }
        #expect(runner.calls.last?.script.contains("if p is not \"\(id)\" then") == false)  // asked for the bytes again
        #expect(details.detail?.art?.key == MusicAdapter.key(id))
        #expect(fetcher.fetched.isEmpty)
    }

    @Test func aRefusalClearsTheDetailsAndStopsTheEvents() async {
        runner.result = Self.spotifyFields(url: "")
        details.follow(Self.spotify)
        await settle { details.detail != nil }
        runner.outcome = .denied                                   // revoked in System Settings (-1743)
        notifications.post(Self.spotifyChange)
        await settle { details.detail == nil }
        #expect(details.detail == nil)
        let runs = runner.calls.count
        runner.result = Self.spotifyFields(url: "")
        notifications.post(Self.spotifyChange)
        await drain()
        #expect(runner.calls.count == runs)                        // no more Apple events this showing
        #expect(details.detail == nil)
    }

    @Test func theOldCoverShowsAtMostHalfASecondThenTheIcon() async throws {
        runner.result = Self.spotifyFields()
        fetcher.serve(Self.artURL, Self.png(r: 0.9, g: 0.1, b: 0.2))
        fetcher.serve(Self.otherArtURL, Self.png(r: 0.1, g: 0.2, b: 0.9), held: true)   // a slow network
        details.follow(Self.spotify)
        await settle { details.detail?.art != nil }
        runner.result = Self.spotifyFields(title: "Next", url: Self.otherArtURL)
        notifications.post(Self.spotifyChange)
        await settle { details.detail?.title == "Next" }
        // Briefly the old cover (or already the icon, if the run was slow): never the new one yet.
        #expect(details.detail?.art == nil || details.detail?.art?.key == Self.artURL)
        await settle { details.detail?.art == nil }
        #expect(details.detail?.art == nil)                       // then the icon
        #expect(details.detail?.title == "Next")
        fetcher.release(Self.otherArtURL)
        await settle { details.detail?.art?.key == Self.otherArtURL }
        #expect(details.detail?.art?.key == Self.otherArtURL)     // and the new cover when it lands
        #expect(IslandNowPlayingDetails.staleCoverSeconds == 0.5)
    }

    @Test func nothingIsReadWhileTheIslandIsHidden() async {
        runner.result = Self.spotifyFields(url: "")
        details.setSurfaceVisible(false)
        details.follow(Self.spotify)                               // shown while locked, say
        await drain()
        #expect(runner.calls.isEmpty && permission.calls.isEmpty)
        #expect(details.followed == nil && notifications.observed.isEmpty)
        details.setSurfaceVisible(true)
        #expect(details.followed == Self.spotify)
        await settle { details.detail != nil }
        details.setSurfaceVisible(false)                           // the screen saver starts
        #expect(details.followed == nil && details.detail == nil)
        await settle { notifications.observed.isEmpty }
        #expect(notifications.observed.isEmpty)
    }

    @Test func aCancelledLaneJobNeverRuns() async {
        final class Flag: Sendable { let value = Mutex(false) }
        let ran = Flag()
        let task = Task { () -> Int? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await AppleScriptLane.perform { ran.value.withLock { $0 = true }; return 1 }
        }
        #expect(await task.value == nil)
        #expect(await AppleScriptLane.runsOnMainThread() == false)   // drains the lane
        #expect(!ran.value.withLock { $0 })
        #expect(await AppleScriptLane.perform { 2 } == 2)
        #expect(await AppleScriptLane.perform(cancellable: false) { 3 } == 3)
    }

    // MARK: Track change, pause

    @Test func aTrackChangeCrossFadesToTheNewCover() async throws {
        runner.result = Self.spotifyFields()
        fetcher.serve(Self.artURL, Self.png(r: 0.9, g: 0.1, b: 0.2))
        fetcher.serve(Self.otherArtURL, Self.png(r: 0.1, g: 0.2, b: 0.9))
        details.follow(Self.spotify)
        await settle { details.detail?.art != nil }
        let first = try #require(details.detail?.art)
        runner.result = Self.spotifyFields(title: "Next", url: Self.otherArtURL)
        notifications.post(Self.spotifyChange)
        await settle { details.detail?.art?.key == Self.otherArtURL }
        let second = try #require(details.detail?.art)
        #expect(details.detail?.title == "Next")
        #expect(IslandCoverSwap.crossFades(from: first, to: second))
        #expect(IslandCoverSwap.duration == IslandMotion.crossFade)
        #expect(!IslandCoverSwap.crossFades(from: second, to: second))
        #expect(IslandCoverSwap.crossFades(from: nil, to: second))  // the icon gives way to the cover
        // Back to the first track: its cover comes from the cache, no second fetch.
        runner.result = Self.spotifyFields()
        notifications.post(Self.spotifyChange)
        await settle { details.detail?.art?.key == Self.artURL }
        #expect(fetcher.fetched == [Self.artURL, Self.otherArtURL])
    }

    @Test func pausedPlayersStillTheBars() async throws {
        runner.result = Self.spotifyFields("paused")
        details.follow(Self.spotify)
        await settle { details.detail != nil }
        #expect(details.detail?.state == .paused)
        let playing = IslandWaveformView.isPlaying(output: true, reported: details.detail?.state)
        #expect(!playing)
        #expect(IslandWaveformView.barsMode(.live, playing: playing) == .resting)
        #expect(IslandWaveformView.isPlaying(output: false, reported: .playing))
        #expect(IslandWaveformView.isPlaying(output: true, reported: nil))      // generic: the output decides
        let bars = IslandMusicVisualTests.bars()
        bars.configure(color: .red, mode: .resting, reduceMotion: false)
        #expect(bars.runningAnimations == 0)
        #expect(!bars.liveRunning)
        // Stopped: the details go (the generic face, until the output ends it).
        runner.result = [.text("stopped")]
        notifications.post(Self.spotifyChange)
        await settle { details.detail == nil }
        #expect(details.detail == nil)
    }

    // MARK: Only for its player, never on main

    @Test func adaptersRunOnlyForTheirOwnPlayer() async {
        runner.result = Self.spotifyFields()
        details.follow("com.google.Chrome")                       // no adapter: nothing at all
        #expect(details.followed == nil)
        #expect(notifications.observed.isEmpty)
        details.follow(Self.music)
        #expect(notifications.observed == [Self.musicChange])
        await settle { details.reads >= 1 }
        let runs = runner.calls.count
        notifications.post(Self.spotifyChange)                    // another player's news: ignored
        await drain()
        #expect(runner.calls.count == runs)
        #expect(runner.calls.allSatisfy { $0.script.contains("com.apple.Music") && !$0.script.contains("spotify") })
        details.follow(nil)
        await settle { notifications.observed.isEmpty }
        #expect(notifications.observed.isEmpty)
        #expect(details.detail == nil)
    }

    @Test func theMediaSourceFollowsTheAppItShows() {
        let scheduler = ManualScheduler()
        let hub = FakeSensorHub(catalog: islandDescriptors())
        let log = ActivityLog(scheduler: scheduler)
        var env = IslandSystemSources.Environment(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                  appName: { IslandMediaSourceTests.names[$0] ?? $0 }, scheduler: scheduler, ownBundleID: "dev.qalm.app")
        env.nowPlaying = details
        env.now = { Date(timeIntervalSinceReferenceDate: scheduler.now) }   // the fake clock
        let sources = IslandSystemSources(environment: env)
        sources.update(enabled: [.nowPlaying], needsFocusState: false)
        hub.publish("audio.clients", .text("com.spotify.client (out)"))
        #expect(details.followed == nil)                          // not shown yet
        scheduler.advance(by: 1)
        #expect(details.followed == Self.spotify)
        hub.publish("audio.clients", .text("com.google.Chrome.helper (out)"))   // Chrome takes over
        #expect(details.followed == nil)
        hub.publish("audio.clients", .text("None"))
        scheduler.advance(by: 10)                                 // the grace ends
        #expect(details.followed == nil)
        hub.publish("audio.clients", .text("com.apple.Music (out)"))
        scheduler.advance(by: 1)
        #expect(details.followed == Self.music)
        sources.stop()
        #expect(details.followed == nil)
    }

    @Test func scriptsPermissionAndFetchesNeverRunOnTheMainThread() async {
        runner.result = Self.spotifyFields()
        fetcher.serve(Self.artURL, Self.png(r: 0.9, g: 0.1, b: 0.2))
        details.follow(Self.spotify)
        await settle { details.detail?.art != nil }
        #expect(!permission.calls.isEmpty && permission.calls.allSatisfy { !$0.onMain })
        #expect(!runner.calls.isEmpty && runner.calls.allSatisfy { !$0.onMain })
        #expect(!fetcher.fetchedOnMain.isEmpty && fetcher.fetchedOnMain.allSatisfy { !$0 })
        #expect(await !AppleScriptLane.runsOnMainThread())
    }

    @Test func notificationsDuringAReadCoalesceIntoOneMore() async {
        runner.result = Self.spotifyFields(url: "")
        details.follow(Self.spotify)
        notifications.post(Self.spotifyChange)
        notifications.post(Self.spotifyChange)
        notifications.post(Self.spotifyChange)
        await settle { details.reads >= 2 }
        await drain()
        #expect(details.reads == 2)
        #expect(runner.calls.count == 2)
    }

    // MARK: Never the real Mac

    /// Island tests never make the live details: no Apple event, no Automation prompt, no network.
    /// The controller's default has none; only the app's `IslandFeature.Dependencies.live()` does.
    @Test func testsNeverReachRealPlayersPermissionOrNetwork() async {
        let made = IslandNowPlayingDetails.liveCreated
        let runs = LiveIslandScriptRunner.runs.withLock { $0 }
        let fetches = LiveIslandArtworkFetcher.fetches.withLock { $0 }
        let checks = LiveIslandAutomationPermission.checks.withLock { $0 }
        // A whole Island as the harness builds it: no live details. (Music showing through the
        // controller is not driven here: until #108 lands, the controller's app directory is the
        // real Mac's, which these tests must not depend on.)
        let h = IslandHarness()
        let controller = h.makeController()
        #expect(controller.content.nowPlaying == nil)
        controller.start()
        controller.stop()
        // The media source with fake details: everything goes through the fakes.
        details.follow(Self.spotify)
        await settle { details.reads >= 1 }
        details.follow(nil)
        #expect(IslandNowPlayingDetails.liveCreated == made)
        #expect(LiveIslandScriptRunner.runs.withLock { $0 } == runs)
        #expect(LiveIslandArtworkFetcher.fetches.withLock { $0 } == fetches)
        #expect(LiveIslandAutomationPermission.checks.withLock { $0 } == checks)
        #expect(IslandController.Dependencies(scheduler: h.scheduler, clock: { Date() }, notifier: h.notifier,
                                              system: h.system, surfaces: h.surfaces).makeNowPlaying() == nil)
    }

    // MARK: Adapters

    @Test func adaptersParseTheirPlayersAndNeverLaunchThem() {
        let spotify = SpotifyAdapter(), music = MusicAdapter()
        #expect(spotify.parse(Self.spotifyFields(), knownArtworkKey: nil)
                == IslandTrackInfo(state: .playing, title: "Song", artist: "Artist", artworkKey: Self.artURL,
                                   artwork: .url(Self.artURL)))
        #expect(spotify.parse([.text("stopped")], knownArtworkKey: nil)?.state == .stopped)
        #expect(spotify.parse([], knownArtworkKey: nil) == nil)
        #expect(spotify.parse([.text("weird")], knownArtworkKey: nil) == nil)
        let unchanged = music.parse([.text("playing"), .text("T"), .text("A"), .text("00FF"), .text("")],
                                    knownArtworkKey: MusicAdapter.key("00FF"))
        #expect(unchanged?.artwork == .unchanged && unchanged?.artworkKey == MusicAdapter.key("00FF"))
        let none = music.parse([.text("playing"), .text("T"), .text("A"), .text("00FF"), .text("")], knownArtworkKey: nil)
        #expect(none?.artwork == nil && none?.artworkKey == nil)
        // Scripts check the player runs first (an Apple event would launch it) and keep the known
        // ID a plain hex literal.
        #expect(spotify.script(knownArtworkKey: nil).hasPrefix("if application id \"com.spotify.client\" is running then"))
        #expect(music.script(knownArtworkKey: nil).hasPrefix("if application id \"com.apple.Music\" is running then"))
        #expect(music.script(knownArtworkKey: "music:12\"AB; do shell script").contains("if p is not \"12ABdec\" then"))
    }

    @Test func theSpokenLabelSaysWhatIsKnown() {
        #expect(IslandNowPlayingDetails.spokenLabel(title: "Song", artist: "Artist", app: "Spotify", playing: true)
                == "Playing Song by Artist on Spotify")
        #expect(IslandNowPlayingDetails.spokenLabel(title: "Song", artist: nil, app: "Music", playing: false)
                == "Paused Song on Music")
        #expect(IslandNowPlayingDetails.spokenLabel(title: nil, artist: nil, app: "Google Chrome", playing: true) == "Playing")
    }

    // MARK: Artwork rules

    @Test func onlyHTTPSURLsAreFetchedAndOnlyUpToTheCap() async {
        #expect(IslandArtworkLoader.acceptableURL(Self.artURL) != nil)
        #expect(IslandArtworkLoader.acceptableURL("http://i.scdn.co/image/x") == nil)
        #expect(IslandArtworkLoader.acceptableURL("file:///etc/passwd") == nil)
        #expect(IslandArtworkLoader.acceptableURL("https://") == nil)
        #expect(IslandArtworkLoader.acceptableURL("") == nil)
        // Hosts: the player's own CDN only; never localhost or an IP literal.
        let spotify = SpotifyAdapter().artworkHosts
        #expect(IslandArtworkLoader.acceptableURL(Self.artURL, hosts: spotify) != nil)
        #expect(IslandArtworkLoader.acceptableURL("https://scdn.co/x", hosts: spotify) != nil)
        #expect(IslandArtworkLoader.acceptableURL("https://evil.example/x", hosts: spotify) == nil)
        #expect(IslandArtworkLoader.acceptableURL("https://notscdn.co/x", hosts: spotify) == nil)
        #expect(IslandArtworkLoader.acceptableURL("https://scdn.co.evil.example/x", hosts: spotify) == nil)
        #expect(IslandArtworkLoader.acceptableURL("https://anything.example/x", hosts: MusicAdapter().artworkHosts) == nil)
        for local in ["https://localhost/a.png", "https://127.0.0.1/a.png", "https://10.0.0.1/a.png", "https://[::1]/a.png",
                      "https://192.168.1.1:8443/a.png", "https://app.localhost/a.png"] {
            #expect(IslandArtworkLoader.acceptableURL(local) == nil, "\(local)")
        }
        // Percent escapes in the host never pass, even under an allowed suffix: a NUL, an encoded
        // `#` or `.` could be decoded into a different host than the one matched.
        for tricky in ["https://127.0.0.1%00.i.scdn.co/a.png", "https://evil.example%23.i.scdn.co/a.png",
                       "https://evil%2Eexample.i.scdn.co/a.png", "https://i.scdn.co./a.png", "https://i..scdn.co/a.png"] {
            #expect(IslandArtworkLoader.acceptableURL(tricky, hosts: spotify) == nil, "\(tricky)")
            #expect(IslandArtworkLoader.acceptableURL(tricky) == nil, "\(tricky)")
        }
        #expect(IslandArtworkLoader.acceptableURL("https://I.SCDN.co/a-b.png", hosts: spotify) != nil)
        let guarded = IslandArtworkLoader(fetcher: fetcher)
        #expect(await guarded.art(key: "h", artwork: .url("https://evil.example/a.png"), hosts: spotify) == nil)
        #expect(fetcher.fetched.isEmpty)
        let loader = IslandArtworkLoader(fetcher: fetcher)
        #expect(await loader.art(key: "a", artwork: .url("http://example.com/a.png"), hosts: ["example.com"]) == nil)
        #expect(await loader.fetches == 0)
        #expect(fetcher.fetched.isEmpty)
        // Too large (a fetcher that ignored the cap): refused.
        fetcher.serve("https://example.com/big.png", Data(count: IslandArtworkLoader.maxBytes + 1))
        #expect(await loader.art(key: "b", artwork: .url("https://example.com/big.png"), hosts: ["example.com"]) == nil)
        // Not an image: refused, never cached.
        fetcher.serve("https://example.com/text", Data("hello".utf8))
        #expect(await loader.art(key: "c", artwork: .url("https://example.com/text"), hosts: ["example.com"]) == nil)
        #expect(await loader.cachedCount == 0)
        // Too many pixels (a decompression bomb), from the network or from Music's bytes: refused
        // before decoding.
        let huge = Self.png(r: 0.9, g: 0.1, b: 0.2, width: IslandArtworkLoader.maxPixelSide + 1, height: 2)
        #expect(IslandArtworkLoader.decode(huge, key: "huge") == nil)
        #expect(await loader.art(key: "d", artwork: .data(huge), hosts: []) == nil)
        fetcher.serve("https://example.com/huge.png", huge)
        #expect(await loader.art(key: "e", artwork: .url("https://example.com/huge.png"), hosts: ["example.com"]) == nil)
        #expect(IslandArtworkLoader.decode(Self.png(r: 0.9, g: 0.1, b: 0.2, width: 4096, height: 2), key: "ok") != nil)
        #expect(IslandArtworkLoader.maxBytes == 1_000_000)
        #expect(LiveIslandArtworkFetcher.timeout == 5)
    }

    @Test func theCacheKeepsTheLastEightCovers() async {
        let loader = IslandArtworkLoader(fetcher: fetcher)
        let png = Self.png(r: 0.2, g: 0.8, b: 0.3)
        for i in 0..<10 { _ = await loader.art(key: "k\(i)", artwork: .data(png), hosts: []) }
        #expect(await loader.cachedCount == IslandArtworkLoader.cacheCapacity)
        #expect(await loader.cachedKeys == (2..<10).map { "k\($0)" })
        var lru = IslandLRU<Int>(capacity: 2)
        lru.set("a", 1)
        lru.set("b", 2)
        #expect(lru.get("a") == 1)                                // "a" is now the most recent
        lru.set("c", 3)
        #expect(lru.get("b") == nil && lru.get("a") == 1 && lru.get("c") == 3)
    }

    // MARK: Geometry

    @Test func musicWingsStaySymmetricAndTheCoverNeverResizesThem() throws {
        let face = IslandFace(IslandTransitionTests.spotify).compactForWings()
        let content = IslandText.wingContent(face)
        #expect(content.left == IslandSymbolView.coverSide(IslandConstants.wingFontSize))
        #expect(content.left == 22)
        #expect(content.smallLeft == IslandSymbolView.side(IslandConstants.tightGlyphSize))   // the tight wing is unchanged
        // The planned wings come from the face alone: the cover arriving or going changes nothing.
        guard case .wings(let wings) = IslandPlanner.liveWings(content, leftSpan: nil, rightSpan: nil) else {
            Issue.record("expected wings")
            return
        }
        #expect(wings.left == wings.right)
        #expect(wings.layout == .split)
        #expect(wings.side == IslandPlanner.liveWingRange.lowerBound)            // the same width as before the cover
        let cover = IslandSymbolView.coverSide(IslandConstants.wingFontSize)
        #expect(cover + 2 * wings.padding <= wings.side)
        #expect(cover <= 32 - 2 * 4)                                              // fits the shortest notch row
        // Web audio may get the browser's cover from the system: its wing is planned at the cover's
        // side too, so nothing resizes when the cover arrives.
        let web = Activity(id: IslandMediaSource.activityID(bundleID: IslandMediaSource.webAudioID), kind: .nowPlaying,
                       lifetime: .ongoing, glyph: ActivityGlyph(symbol: "globe"), readout: .text("Playing"), title: "Web audio")
        #expect(IslandFace(web).showsCover && IslandFace(web).mediaKey == IslandMediaSource.webAudioID)
        #expect(IslandMusicCover.cornerRadius(22) == 5)
        // Any player can now show a cover (the system's Now Playing): every music face plans its width.
        let chrome = Activity(id: IslandMediaSource.activityID(bundleID: "com.google.Chrome"), kind: .nowPlaying,
                              lifetime: .ongoing, glyph: ActivityGlyph(symbol: "play.fill"), readout: .text("Playing"),
                              title: "Google Chrome", subtitle: "Playing audio")
        #expect(IslandFace(chrome).showsCover && IslandFace(IslandTransitionTests.spotify).showsCover)
        #expect(IslandText.wingContent(IslandFace(chrome)).left == content.left)
        // The measured rules (full screen, an auto-hidden bar): still one width for both sides.
        for spans: (CGFloat, CGFloat) in [(300, 300), (60, 300), (300, 60), (48, 48)] {
            if case .wings(let measured) = IslandPlanner.collapsedMode(content, leftSpan: spans.0, rightSpan: spans.1) {
                #expect(measured.left == measured.right)
                if measured.layout == .split { #expect(cover + 2 * measured.padding <= measured.side) }
            }
        }
    }
}
