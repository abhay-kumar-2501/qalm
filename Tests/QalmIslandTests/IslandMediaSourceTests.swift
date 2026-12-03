import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// The app playing sound (`media.nowPlaying.<bundle id>`): debounced, never qalm, never a call.
@MainActor @Suite struct IslandMediaSourceTests {
    let scheduler = ManualScheduler()
    let hub = FakeSensorHub(catalog: islandDescriptors())
    let log: ActivityLog
    let sources: IslandSystemSources

    static let names = ["com.spotify.client": "Spotify", "com.apple.Safari": "Safari", "com.apple.Music": "Music"]

    init() {
        log = ActivityLog(scheduler: scheduler)
        sources = IslandSystemSources(environment: .init(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                         appName: { Self.names[$0] ?? $0 },
                                                         scheduler: scheduler, ownBundleID: "dev.qalm.app"))
        sources.update(enabled: [.nowPlaying], needsFocusState: false)
    }

    func clients(_ text: String) { hub.publish("audio.clients", .text(text)) }

    var shown: [Activity] { log.posted.filter { $0.id.hasPrefix("media.nowPlaying") } }

    @Test func listensToTheAudioClientsEventOnly() {
        #expect(sources.installedKinds == [.nowPlaying])
        #expect(hub.activeSubscriptions.map(\.ids) == [["audio.clients"]])
        #expect(hub.activeSubscriptions.map(\.demand) == [.event])
        #expect(hub.load.timedTiers.isEmpty)
        #expect(scheduler.pending == 0)                          // silent: no one-shot
        sources.stop()
        #expect(hub.activeSubscriptions.isEmpty)
    }

    @Test func showsAfterTwoSecondsOfContinuousOutput() throws {
        clients("com.spotify.client (out)")
        #expect(shown.isEmpty)
        #expect(scheduler.pending == 1)
        scheduler.advance(by: 1.9)
        #expect(shown.isEmpty)
        scheduler.advance(by: 0.2)
        let activity = try #require(shown.last)
        #expect(activity.id == "media.nowPlaying.com.spotify.client")
        #expect(activity.lifetime == .ongoing)
        #expect(activity.title == "Spotify")
        #expect(activity.readout == .text("Playing"))
        #expect(activity.subtitle == nil)
        #expect(IslandRanking.rank(of: activity) == IslandRank(islandClass: .ongoing, rank: 4, badgeOnly: false,
                                                               isNotice: false, isRateLimited: false, isPrivacy: false))
        #expect(IslandFace(activity).appBundleID == "com.spotify.client")   // drawn with the app's icon
        #expect(scheduler.pending == 0)
        clients("None")
        #expect(log.ended == ["media.nowPlaying.com.spotify.client"])
    }

    @Test func shortSoundsNeverShow() {
        clients("com.apple.Safari (out)")
        scheduler.advance(by: 1)
        clients("None")
        #expect(scheduler.pending == 0)
        scheduler.advance(by: 5)
        #expect(shown.isEmpty)
    }

    @Test func aBreakRestartsTheWait() throws {
        clients("com.apple.Music (out)")
        scheduler.advance(by: 1.5)
        clients("None")
        scheduler.advance(by: 0.1)
        clients("com.apple.Music (out)")                          // at 1.6 s
        scheduler.advance(by: 0.5)                                // 2.1 s: not two seconds unbroken
        #expect(shown.isEmpty)
        scheduler.advance(by: 1.6)                                // 3.7 s
        #expect(try #require(shown.last).title == "Music")
    }

    @Test func browsersReadPlayingAudio() throws {
        clients("com.apple.Safari (out)")
        scheduler.advance(by: 2)
        let activity = try #require(shown.last)
        #expect(activity.title == "Safari")
        #expect(activity.subtitle == "Playing audio")
    }

    @Test func qalmItselfAndCallsAreLeftOut() {
        clients("dev.qalm.app (out)")
        clients("us.zoom.xos (in, out)")
        #expect(scheduler.pending == 0)
        scheduler.advance(by: 5)
        #expect(shown.isEmpty)
    }

    @Test func turningTheKindOffEndsItAndCancelsTheWait() {
        clients("com.spotify.client (out)")
        scheduler.advance(by: 2)
        #expect(shown.count == 1)
        clients("com.spotify.client (out) · com.apple.Safari (out)")
        sources.update(enabled: [], needsFocusState: false)
        #expect(log.ended.contains("media.nowPlaying.com.spotify.client"))
        #expect(scheduler.pending == 0)
        #expect(hub.activeSubscriptions.isEmpty)
    }

    @Test func parsesTheClientsText() {
        #expect(IslandMediaSource.playing(.text("a.b (out) · c.d (in) · e.f (in, out) · dev.qalm.app (out)"),
                                          ownBundleID: "dev.qalm.app") == ["a.b"])
        #expect(IslandMediaSource.playing(.text("None"), ownBundleID: nil).isEmpty)
        #expect(IslandMediaSource.bundleID(fromActivityID: "media.nowPlaying.com.apple.Music") == "com.apple.Music")
        #expect(IslandMediaSource.bundleID(fromActivityID: "media.nowPlaying") == nil)
    }
}
