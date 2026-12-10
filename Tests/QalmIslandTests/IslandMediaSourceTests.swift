import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// The media player playing sound (`media.nowPlaying.<bundle id>`): helpers resolved to their
/// app, known players and browsers only, debounced on start, smoothed on stop.
@MainActor @Suite struct IslandMediaSourceTests {
    let scheduler = ManualScheduler()
    let hub = FakeSensorHub(catalog: islandDescriptors())
    let log: ActivityLog
    let sources: IslandSystemSources

    static let names = ["com.spotify.client": "Spotify", "com.google.Chrome": "Google Chrome", "com.apple.Music": "Music"]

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

    @Test func aPlayerShowsAfterAShortWaitAndEndsAfterTheGrace() throws {
        clients("com.spotify.client (out)")
        #expect(shown.isEmpty)
        #expect(scheduler.pending == 1)
        scheduler.advance(by: IslandMediaSource.playerDebounceSeconds - 0.05)
        #expect(shown.isEmpty)
        scheduler.advance(by: 0.1)
        let activity = try #require(shown.last)
        #expect(activity.id == "media.nowPlaying.com.spotify.client")
        #expect(activity.lifetime == .ongoing)
        #expect(activity.title == "Spotify")
        #expect(activity.readout == .text("Playing"))
        #expect(activity.subtitle == nil)
        #expect(IslandFace(activity).appBundleID == "com.spotify.client")   // drawn with the app's icon
        #expect(scheduler.pending == 0)
        clients("None")
        #expect(log.ended.isEmpty)                               // a short gap: it stays
        scheduler.advance(by: 2.9)
        #expect(log.ended.isEmpty)
        scheduler.advance(by: 0.2)
        #expect(log.ended == ["media.nowPlaying.com.spotify.client"])
        #expect(scheduler.pending == 0)
    }

    @Test func aShortGapNeverFlickers() {
        clients("com.apple.Music (out)")
        scheduler.advance(by: 2)
        #expect(shown.count == 1)
        clients("None")                                          // a track change
        scheduler.advance(by: 1)
        clients("com.apple.Music (out)")
        scheduler.advance(by: 10)
        #expect(log.ended.isEmpty)
        #expect(shown.count == 1)                                // never re-posted
        #expect(scheduler.pending == 0)
    }

    @Test func anotherPlayerTakesOverWithoutAFreshWait() throws {
        clients("com.apple.Music (out)")
        scheduler.advance(by: 2)
        clients("com.spotify.client (out)")                      // Music stopped, Spotify plays
        #expect(log.ended == ["media.nowPlaying.com.apple.Music"])
        #expect(try #require(shown.last).title == "Spotify")
        #expect(scheduler.pending == 0)
    }

    @Test func browserHelpersResolveToTheirAppAndWebKitReadsWebAudio() throws {
        clients("com.google.Chrome.helper (out)")
        scheduler.advance(by: 2)
        let chrome = try #require(shown.last)
        #expect(chrome.id == "media.nowPlaying.com.google.Chrome")
        #expect(chrome.title == "Google Chrome")
        #expect(chrome.subtitle == "Playing audio")
        #expect(IslandFace(chrome).appBundleID == "com.google.Chrome")
        clients("com.apple.WebKit.GPU (out)")
        let web = try #require(shown.last)
        #expect(web.title == "Web audio")
        #expect(web.glyph.symbol == "globe")
        #expect(IslandFace(web).appBundleID == nil)              // no one app's icon
    }

    @Test func shortSoundsNeverShow() {
        clients("com.apple.WebKit.GPU (out)")
        scheduler.advance(by: 1)
        clients("None")
        #expect(scheduler.pending == 0)
        scheduler.advance(by: 5)
        #expect(shown.isEmpty)
    }

    @Test func aBreakBeforeShowingRestartsTheWait() throws {
        clients("com.google.Chrome.helper (out)")
        scheduler.advance(by: 1.2)
        clients("None")
        scheduler.advance(by: 0.1)
        clients("com.google.Chrome.helper (out)")                 // at 1.3 s
        scheduler.advance(by: 0.5)                                // 1.8 s: not 1.5 s unbroken
        #expect(shown.isEmpty)
        scheduler.advance(by: 1.1)                                // 2.9 s
        #expect(try #require(shown.last).title == "Google Chrome")
    }

    /// Review round 3: a dedicated player shows in about 0.3 s; a browser keeps the longer wait
    /// (a short page sound never shows).
    @Test func playersShowFastBrowsersWaitLonger() {
        // Counted as "Playing" posts: a silent player is re-posted "Paused" before it ends.
        var playing: Int { shown.filter { $0.readout == .text("Playing") }.count }
        clients("com.apple.Music (out)")
        scheduler.advance(by: 0.35)
        #expect(playing == 1)
        clients("None")
        scheduler.advance(by: 5)
        clients("com.google.Chrome.helper (out)")
        scheduler.advance(by: 0.35)
        #expect(playing == 1)                                     // the browser still waits
        scheduler.advance(by: IslandMediaSource.browserDebounceSeconds)
        #expect(playing == 2)
    }

    @Test func silentHelpersQalmAndCallsAreLeftOut() {
        clients("com.tinyspeck.slackmacgap.helper (out) · com.microsoft.VSCode.helper (out)")   // Electron, silent
        clients("dev.qalm.app (out)")
        clients("us.zoom.xos (in, out)")
        #expect(scheduler.pending == 0)
        scheduler.advance(by: 30)
        #expect(shown.isEmpty)
    }

    @Test func turningTheKindOffEndsItAndCancelsTheOneShots() {
        clients("com.spotify.client (out)")
        scheduler.advance(by: 2)
        #expect(shown.count == 1)
        clients("None")                                           // the grace is pending
        #expect(scheduler.pending == 1)
        sources.update(enabled: [], needsFocusState: false)
        #expect(log.ended.contains("media.nowPlaying.com.spotify.client"))
        #expect(scheduler.pending == 0)
        #expect(hub.activeSubscriptions.isEmpty)
    }

    @Test func ranksBelowTimersAndClaude() {
        let media = Activity(id: "media.nowPlaying.com.apple.Music", kind: .nowPlaying, lifetime: .ongoing,
                             glyph: ActivityGlyph(symbol: "play.fill"), readout: .text("Playing"), title: "Music")
        let rank = IslandRanking.rank(of: media)
        #expect(rank.islandClass == .ongoing)
        #expect(rank.rank > IslandRanking.rank(of: islandActivity("timer.running", .timer, .ongoing)).rank)
        #expect(rank.rank > IslandRanking.rank(of: islandActivity("claude.streaming", .claude, .ongoing)).rank)
        #expect(!rank.isQuietInFocus)
    }

    @Test func parsesTheClientsText() {
        let apps = IslandAppDirectory(system: IslandNamedAppSystem(appName: { Self.names[$0] ?? $0 }), background: .inline)
        func playing(_ text: String, own: String? = nil) -> Set<String> {
            Set(IslandMediaSource.playing(IslandAudioProcess.parse(text), ownBundleID: own, apps: apps).keys)
        }
        #expect(playing("com.spotify.client (out) · com.apple.Music (in) · com.apple.podcasts (in, out) · dev.qalm.app (out)",
                        own: "dev.qalm.app") == ["com.spotify.client"])
        #expect(playing("com.google.Chrome.helper.Renderer (out)") == ["com.google.Chrome"])
        #expect(playing("None").isEmpty)
        #expect(IslandMediaSource.owningApp("com.tinyspeck.slackmacgap.helper") == "com.tinyspeck.slackmacgap")
        #expect(IslandMediaSource.owningApp("com.apple.Music") == "com.apple.Music")
        #expect(IslandMediaSource.bundleID(fromActivityID: "media.nowPlaying.com.apple.Music") == "com.apple.Music")
        #expect(IslandMediaSource.bundleID(fromActivityID: "media.nowPlaying") == nil)
    }
}
