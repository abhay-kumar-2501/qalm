import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmIsland

/// The music signature: symmetric wings (app icon left, bars right), live bars from the meter,
/// a labelled ambient otherwise, the flat line on pause, the tint chain, two players, an app
/// quitting, and everything stopping when it cannot be seen.
@MainActor @Suite struct IslandMusicVisualTests {
    let scheduler = ManualScheduler()
    let hub = FakeSensorHub(catalog: islandDescriptors())
    let log: ActivityLog
    let sources: IslandSystemSources

    init() {
        log = ActivityLog(scheduler: scheduler)
        let names = ["com.spotify.client": "Spotify", "com.google.Chrome": "Google Chrome", "com.apple.Music": "Music"]
        var env = IslandSystemSources.Environment(hub: hub, activities: log.center, verbs: VerbRegistry(),
                                                  appName: { names[$0] ?? $0 },
                                                  scheduler: scheduler, ownBundleID: "dev.qalm.app")
        let clock = scheduler
        env.now = { Date(timeIntervalSinceReferenceDate: clock.now) }   // the fake clock
        sources = IslandSystemSources(environment: env)
        sources.update(enabled: [.nowPlaying], needsFocusState: false)
    }

    func clients(_ text: String) { hub.publish("audio.clients", .text(text)) }
    var shown: [Activity] { log.posted.filter { $0.id.hasPrefix("media.nowPlaying") } }

    static func bars(visible: Bool = true) -> IslandMusicBarsView {
        let view = IslandMusicBarsView(frame: CGRect(x: 0, y: 0, width: IslandWaveformView.width,
                                                     height: IslandWaveformView.maxHeight))
        view.isOnScreen = { _ in visible }
        view.lowPower = { false }
        view.makeLink = { _ in nil }
        return view
    }

    // MARK: Geometry

    @Test func playingAndPausedMusicFacesAreBalancedAndTheSameWidth() throws {
        let playing = IslandFace(IslandTransitionTests.spotify).compactForWings()
        var pausedActivity = IslandTransitionTests.spotify
        pausedActivity.readout = .text(IslandMediaSource.pausedText)
        let paused = IslandFace(pausedActivity).compactForWings()
        #expect(playing.playing && !paused.playing)
        let a = IslandText.wingContent(playing), b = IslandText.wingContent(paused)
        #expect(a == b)                                           // pausing never moves the wings
        for spans: (CGFloat, CGFloat) in [(300, 300), (120, 300), (300, 120)] {
            guard case .wings(let wings) = IslandPlanner.collapsedMode(a, leftSpan: spans.0, rightSpan: spans.1) else {
                Issue.record("expected wings")
                continue
            }
            #expect(wings.layout == .split)
            #expect(abs(wings.left - wings.right) <= 1)
        }
        // No room on one side: never an uneven pair.
        let narrow = IslandPlanner.collapsedMode(a, leftSpan: 2, rightSpan: 300)
        if case .wings(let wings) = narrow { #expect(wings.layout != .split || abs(wings.left - wings.right) <= 1) }
        // Pausing keeps the face's identity (no entrance); another app is a new face (cross-fade, scale in).
        #expect(IslandFace(pausedActivity).appBundleID == playing.appBundleID)
    }

    // MARK: Pause, resume, quit, two players

    @Test func silenceReadsPausedThenEndsAndSoundResumes() throws {
        clients("com.spotify.client (out)")
        scheduler.advance(by: 1)
        #expect(shown.count == 1)
        clients("None")
        scheduler.advance(by: IslandMediaSource.pauseSeconds - 0.1)
        #expect(shown.count == 1)                                 // a track change's gap: still "Playing"
        scheduler.advance(by: 0.2)
        let paused = try #require(shown.last)
        #expect(paused.readout == .text(IslandMediaSource.pausedText))
        #expect(!IslandFace(paused).playing)
        #expect(scheduler.pending == 1)
        clients("com.spotify.client (out)")                       // resumed
        #expect(try #require(shown.last).readout == .text("Playing"))
        #expect(IslandFace(try #require(shown.last)).playing)
        #expect(scheduler.pending == 0)
        #expect(log.ended.isEmpty)
    }

    @Test func anAppQuittingMidSongPausesThenExitsGracefully() {
        clients("com.apple.Music (out)")
        scheduler.advance(by: 1)
        clients("None")                                           // the app quit: its output is gone
        scheduler.advance(by: IslandMediaSource.graceSeconds - 0.1)
        #expect(log.ended.isEmpty)
        #expect(shown.last?.readout == .text(IslandMediaSource.pausedText))
        scheduler.advance(by: 0.2)
        #expect(log.ended == ["media.nowPlaying.com.apple.Music"])
        #expect(scheduler.pending == 0)
    }

    @Test func theMostRecentPlayerWins() throws {
        clients("com.apple.Music (out)")
        scheduler.advance(by: 1)
        clients("com.apple.Music (out) · com.spotify.client (out)")   // Spotify starts while Music plays
        #expect(scheduler.pending == 1)
        scheduler.advance(by: IslandMediaSource.playerDebounceSeconds + 0.05)
        #expect(log.ended.isEmpty)                                // Music has not held 3 s yet
        scheduler.advance(by: IslandMediaSource.minimumHoldSeconds)
        #expect(log.ended == ["media.nowPlaying.com.apple.Music"])
        #expect(try #require(shown.last).id == "media.nowPlaying.com.spotify.client")
        // A short browser sound never steals it.
        clients("com.apple.Music (out) · com.spotify.client (out) · com.google.Chrome.helper (out)")
        scheduler.advance(by: 0.5)
        clients("com.apple.Music (out) · com.spotify.client (out)")
        scheduler.advance(by: 5)
        #expect(try #require(shown.last).id == "media.nowPlaying.com.spotify.client")
        #expect(scheduler.pending == 0)
    }

    @Test func twoPlayersDroppingOutBrieflyNeverSwap() throws {
        clients("com.apple.Music (out)")
        scheduler.advance(by: 5)
        clients("com.apple.Music (out) · com.spotify.client (out)")
        scheduler.advance(by: 1)
        #expect(try #require(shown.last).id == "media.nowPlaying.com.spotify.client")   // a real start wins
        scheduler.advance(by: 5)
        let swaps = log.ended.count
        // Music drops out briefly: no newcomer.
        clients("com.spotify.client (out)")
        scheduler.advance(by: 0.5)
        clients("com.apple.Music (out) · com.spotify.client (out)")
        scheduler.advance(by: 5)
        // Spotify (shown) drops out briefly while Music keeps playing: it waits out its grace.
        clients("com.apple.Music (out)")
        scheduler.advance(by: 0.5)
        clients("com.apple.Music (out) · com.spotify.client (out)")
        scheduler.advance(by: 10)
        #expect(log.ended.count == swaps)
        #expect(try #require(shown.last).id == "media.nowPlaying.com.spotify.client")
        #expect(scheduler.pending == 0)
    }

    // MARK: Bars

    @Test func pauseEasesToAFlatLineOnTheSharedSpringAndResumeEasesBack() throws {
        let view = Self.bars()
        view.configure(color: .systemGreen, mode: .ambient, reduceMotion: false)
        #expect(view.runningAnimations == IslandMusicBarsView.rest.count)
        view.configure(color: .systemGreen, mode: .resting, reduceMotion: false)
        #expect(view.runningAnimations == 0)                      // nothing runs while paused
        #expect(view.barHeights.allSatisfy { $0 == IslandWaveformView.restingHeight })
        let spring = try #require(view.settleAnimations.first)
        #expect(spring.keyPath == "bounds.size.height")
        #expect(abs(spring.damping / (2 * (spring.stiffness * spring.mass).squareRoot()) - 1) < 0.02)   // critically damped
        view.configure(color: .systemGreen, mode: .ambient, reduceMotion: false)
        #expect(view.barHeights == IslandMusicBarsView.rest.map { IslandWaveformView.maxHeight * $0 })
        #expect(!view.settleAnimations.isEmpty)
        #expect(view.runningAnimations == IslandMusicBarsView.rest.count)
    }

    @Test func liveBarsFollowTheMeterSmoothlyAndStopWhenHiddenPausedOrLowPower() {
        var visible = true
        var lowPower = false
        let view = Self.bars()
        view.isOnScreen = { _ in visible }
        view.lowPower = { lowPower }
        final class Box { var level = AudioLevels(rms: 0.5, peak: 0.7) }
        let box = Box()
        view.levels = { box.level }
        view.configure(color: .systemGreen, mode: .live, reduceMotion: false)
        #expect(view.liveRunning)
        #expect(view.runningAnimations == 0)
        var t = 0.0
        for _ in 0..<30 { t += 1.0 / 30; view.advance(at: t) }
        let loud = view.barHeights
        #expect(loud.contains { $0 > IslandWaveformView.minHeight + 4 })
        #expect(loud.allSatisfy { $0 <= IslandWaveformView.maxHeight })
        box.level = .silent
        t += 1.0 / 30
        view.advance(at: t)
        #expect(zip(view.barHeights, loud).allSatisfy { $0 < $1 && $0 > IslandWaveformView.minHeight })   // decays, never drops
        visible = false
        view.refresh()
        #expect(!view.liveRunning)
        visible = true
        view.refresh()
        #expect(view.liveRunning)
        lowPower = true
        view.refresh()
        #expect(!view.liveRunning)
        lowPower = false
        view.refresh()
        view.configure(color: .systemGreen, mode: .resting, reduceMotion: false)
        #expect(!view.liveRunning)
    }

    @Test func frameRatesAreCapped() {
        #expect(IslandMusicBarsView.liveFrameRate.maximum <= 30)
        #expect(IslandMusicBarsView.ambientFrameRate.minimum >= 8 && IslandMusicBarsView.ambientFrameRate.maximum <= 20)
        let view = Self.bars()
        view.configure(color: .systemGreen, mode: .ambient, reduceMotion: false)
        #expect(view.animationFrameRates.count == IslandMusicBarsView.rest.count)
        #expect(view.animationFrameRates.allSatisfy { $0.maximum <= 20 && $0.minimum >= 8 })
    }

    @Test func reduceMotionKeepsLiveLevelsWithoutAnimationAndCrossFadesChanges() {
        let view = Self.bars()
        final class Box { var level = AudioLevels(rms: 0.5, peak: 0.5) }
        let box = Box()
        view.levels = { box.level }
        view.configure(color: .systemGreen, mode: .ambient, reduceMotion: true)
        #expect(view.runningAnimations == 0)                      // no breathing
        view.configure(color: .systemGreen, mode: .live, reduceMotion: true)
        #expect(view.isCrossFading)
        #expect(view.liveRunning)                                 // a level meter is information: it keeps updating
        view.advance(at: 1)
        let expected = IslandWaveformView.barFractions(level: Double(box.level.displayLevel), peak: Double(box.level.displayPeak))
            .map(IslandBarSmoother.calm).map(IslandWaveformView.height(fraction:))
        #expect(view.barHeights == expected)                      // the level at once: no smoothing
        box.level = .silent
        view.advance(at: 1.04)
        #expect(view.barHeights.allSatisfy { $0 == IslandWaveformView.minHeight })   // no decay tail
        #expect(view.settleAnimations.isEmpty && view.runningAnimations == 0)
        #expect(IslandWaveformView.accessibilityValue(.live) == "Live waveform")
        view.configure(color: .systemGreen, mode: .resting, reduceMotion: true)
        #expect(view.settleAnimations.isEmpty)                    // no spring, the line lands at once
        #expect(view.barHeights.allSatisfy { $0 == IslandWaveformView.restingHeight })
    }

    @Test func stoppingWhileLiveRestsAtStillHeightsAndLowPowerIsLabelled() {
        var lowPower = false
        let view = Self.bars()
        view.lowPower = { lowPower }
        view.levels = { AudioLevels(rms: 0.5, peak: 0.7) }
        view.configure(color: .systemGreen, mode: .live, reduceMotion: false)
        for i in 1...20 { view.advance(at: Double(i) / 30) }
        #expect(view.barHeights != view.stillHeights)
        lowPower = true
        view.refresh()
        #expect(!view.liveRunning)
        #expect(view.barHeights == view.stillHeights)             // never frozen mid-level
        #expect(view.settleAnimations.isEmpty)
        #expect(IslandWaveformView.accessibilityValue(.live, lowPower: true).contains("Low Power"))
    }

    @Test func steadyLevelsDrawNothing() {
        let view = Self.bars()
        view.levels = { AudioLevels(rms: 0.3, peak: 0.3) }
        view.configure(color: .systemGreen, mode: .live, reduceMotion: false)
        for i in 1...120 { view.advance(at: Double(i) / 30) }     // settles inside the dead band
        let count = view.drawCount
        for i in 121...150 { view.advance(at: Double(i) / 30) }
        #expect(view.drawCount == count)
    }

    @Test func theTintFollowsASystemColorChange() {
        let view = Self.bars()
        view.configure(color: .systemGreen, mode: .ambient, reduceMotion: false)
        view.tint = { .systemOrange }
        let before = view.barColor
        view.systemColorsChanged()                                // what NSSystemColorsDidChange calls
        #expect(view.barColor != nil && view.barColor != before)
    }

    @Test func removingTheViewFromARealWindowStopsTheRealLink() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 40, height: 20), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = IslandMusicBarsView(frame: CGRect(x: 0, y: 0, width: IslandWaveformView.width,
                                                     height: IslandWaveformView.maxHeight))
        view.isOnScreen = { $0.window != nil }                    // the window is never ordered in
        view.lowPower = { false }
        view.levels = { AudioLevels(rms: 0.5, peak: 0.5) }
        window.contentView?.addSubview(view)
        view.configure(color: .systemGreen, mode: .live, reduceMotion: false)
        #expect(view.liveRunning && view.hasLink)                 // the real display link
        view.removeFromSuperview()
        #expect(!view.liveRunning && !view.hasLink)
        window.close()
    }

    // MARK: Visibility (the bars sat still while Spotify played)

    @Test func aNonActivatingPanelOnScreenShowsTheBarsWhateverItsOcclusionSays() {
        func state(_ ordered: Bool, _ screen: Bool, _ occlusion: Bool, _ panel: Bool) -> Bool {
            IslandBarsWindowState(ordered: ordered, onScreen: screen, occlusionVisible: occlusion, nonactivatingPanel: panel).shows
        }
        #expect(state(true, true, false, true))                   // the Island panel, occlusion without .visible
        #expect(state(true, true, true, false))                   // any window the system calls visible
        #expect(!state(true, true, false, false))                 // an ordinary covered window
        #expect(!state(false, true, true, true))                  // ordered out
        #expect(!state(true, false, true, true))                  // on no display
        let panel = IslandPanel()
        #expect(IslandBarsWindowState(window: panel).nonactivatingPanel)
        #expect(!IslandBarsWindowState(window: panel).ordered)    // never ordered in
    }

    /// The bars in the real Island panel (never ordered in: its ordering and occlusion are
    /// injected, its style is read): playing moves them, pausing rests them, resuming moves them
    /// again, and ordering the panel out or in is noticed without any occlusion change.
    @Test func barsInTheIslandPanelMoveWhilePlayingEvenWithoutOcclusionVisible() {
        let panel = IslandPanel()
        let view = IslandMusicBarsView(frame: CGRect(x: 0, y: 0, width: IslandWaveformView.width,
                                                     height: IslandWaveformView.maxHeight))
        view.lowPower = { false }
        view.makeLink = { _ in nil }
        var ordered = true
        view.windowState = { window in
            var state = IslandBarsWindowState(window: window)
            state.ordered = ordered
            state.onScreen = true
            state.occlusionVisible = false                        // what macOS reported for the panel
            return state
        }
        panel.contentView?.addSubview(view)
        // Playing, no System Audio Recording: the meter is never live, so the bars breathe.
        let mode = IslandWaveformView.barsMode(.needsPermission, playing: true)
        #expect(mode == .ambient)
        view.configure(color: .systemGreen, mode: mode, reduceMotion: false)
        #expect(view.runningAnimations == IslandMusicBarsView.rest.count)
        #expect(view.animationFrameRates.count == IslandMusicBarsView.rest.count)
        view.configure(color: .systemGreen, mode: IslandWaveformView.barsMode(.needsPermission, playing: false),
                       reduceMotion: false)
        #expect(view.runningAnimations == 0)                      // paused: the flat line
        #expect(view.barHeights.allSatisfy { $0 == IslandWaveformView.restingHeight })
        view.configure(color: .systemGreen, mode: mode, reduceMotion: false)
        #expect(view.runningAnimations == IslandMusicBarsView.rest.count)   // resumed: moving again
        ordered = false
        panel.orderOut(nil)                                       // posts the ordering change
        #expect(view.runningAnimations == 0)
        ordered = true
        NotificationCenter.default.post(name: .islandPanelDidChangeOrdering, object: panel)
        #expect(view.runningAnimations == IslandMusicBarsView.rest.count)
        // Live levels in the same panel: the link runs and the heights follow the levels.
        view.levels = { AudioLevels(rms: 0.6, peak: 0.8) }
        view.configure(color: .systemGreen, mode: .live, reduceMotion: false)
        #expect(view.liveRunning && view.runningAnimations == 0)
        let before = view.barHeights
        var t = 0.0
        for _ in 0..<10 { t += 1.0 / 30; view.advance(at: t) }
        #expect(view.barHeights != before)
        view.removeFromSuperview()
        #expect(!view.liveRunning)
    }

    @Test func playingWithoutAudioPermissionNeverReadsPausedWhileTheOutputRuns() throws {
        clients("com.spotify.client (out)")
        scheduler.advance(by: 1)
        #expect(shown.last?.readout == .text("Playing"))
        // No tap, so no levels: the play state comes from the app's output alone.
        for _ in 0..<20 {
            clients("com.spotify.client (out)")
            scheduler.advance(by: 1)
        }
        #expect(!shown.contains { $0.readout == .text(IslandMediaSource.pausedText) })
        #expect(try #require(shown.last).readout == .text("Playing"))
    }

    @Test func theSmootherIsCalmAndJitterFree() {
        var smoother = IslandBarSmoother(count: 1)
        smoother.step(toward: [0.8], dt: 1.0 / 30)
        let rise = smoother.values[0]
        var down = IslandBarSmoother(count: 1)
        for _ in 0..<60 { down.step(toward: [0.8], dt: 1.0 / 30) }
        let top = down.values[0]
        down.step(toward: [0], dt: 1.0 / 30)
        #expect(rise > top - down.values[0])                      // quick attack, slower decay
        let before = down.values
        down.step(toward: [before[0] + IslandBarSmoother.deadBand / 2], dt: 1.0 / 30)
        #expect(down.values == before)                            // a tiny wobble moves nothing
        #expect(IslandBarSmoother.calm(0.1) < 0.1)                // soft music stays calm
        #expect(IslandBarSmoother.calm(0.5) == 0.5)
    }

    // MARK: Labels

    @Test func withoutLiveLevelsTheAmbientIsLabelled() {
        #expect(IslandWaveformView.barsMode(.denied, playing: true) == .ambient)
        #expect(IslandWaveformView.barsMode(.needsPermission, playing: true) == .ambient)
        #expect(IslandWaveformView.barsMode(.unavailable(.noSignal), playing: true) == .ambient)
        #expect(IslandWaveformView.barsMode(nil, playing: true) == .ambient)          // web audio
        #expect(IslandWaveformView.barsMode(.live, playing: true) == .live)
        #expect(IslandWaveformView.barsMode(.live, playing: false) == .resting)
        #expect(IslandWaveformView.accessibilityValue(.ambient).contains("not live"))
        #expect(IslandContentModel.waveformStatus(.denied, awaiting: false, enabled: true).hasPrefix("Animated"))
        #expect(IslandContentModel.waveformStatus(.unavailable(.noSignal), awaiting: false, enabled: true).hasPrefix("Animated"))
        #expect(IslandContentModel.waveformStatus(.live, awaiting: false, enabled: false).hasPrefix("Animated"))
        #expect(IslandContentModel.waveformStatus(.live, awaiting: false, enabled: true) == "Live waveform")
    }

    // MARK: Tint

    @Test func theTintFallsBackFromIconToAccentToWhiteAndAlwaysReadsOnBlack() {
        let green = IslandMusicTint.RGB(r: 0.12, g: 0.84, b: 0.38)
        let navy = IslandMusicTint.RGB(r: 0.05, g: 0.05, b: 0.3)
        #expect(IslandMusicTint.resolve(icon: green, accent: navy).source == .icon)
        #expect(IslandMusicTint.resolve(icon: green, accent: navy).color == green)    // already readable
        #expect(IslandMusicTint.resolve(icon: nil, accent: navy).source == .accent)
        #expect(IslandMusicTint.resolve(icon: nil, accent: nil).source == .white)
        let lifted = IslandMusicTint.resolve(icon: navy, accent: nil).color
        #expect(IslandMusicTint.contrastOnBlack(navy) < IslandMusicTint.minimumContrast)
        #expect(IslandMusicTint.contrastOnBlack(lifted) >= IslandMusicTint.minimumContrast)
        #expect(lifted.b >= lifted.r)                             // still reads as its hue
        // A bundle ID no app has: the accent (or white), never a crash.
        let unknown = IslandMusicTint.color(for: "invalid.example.\(UUID().uuidString)")
        #expect(unknown.alphaComponent == 1)
    }

    // MARK: Marquee

    @Test func theMarqueeScrollsOnlyWhenTheTextOverflows() {
        #expect(IslandMarqueeText.overflow(textWidth: 80, available: 120) == 0)
        #expect(IslandMarqueeText.overflow(textWidth: 200, available: 120) == 80)
        #expect(!IslandMarqueeText.scrolls(overflow: 0, reduceMotion: false))
        #expect(IslandMarqueeText.scrolls(overflow: 80, reduceMotion: false))
        #expect(!IslandMarqueeText.scrolls(overflow: 80, reduceMotion: true))
        #expect(IslandMarqueeText.offset(overflow: 80, rightToLeft: false, scrolled: false) == 0)
        #expect(IslandMarqueeText.offset(overflow: 80, rightToLeft: false, scrolled: true) == -80)
        #expect(IslandMarqueeText.offset(overflow: 80, rightToLeft: true, scrolled: false) == -80)
        // A right-to-left layout mirrors offsets: only text running against the layout starts far.
        #expect(IslandMarqueeText.offset(overflow: 80, rightToLeft: true, layoutRightToLeft: true, scrolled: false) == 0)
        #expect(IslandMarqueeText.offset(overflow: 80, rightToLeft: true, layoutRightToLeft: true, scrolled: true) == -80)
        #expect(IslandMarqueeText.offset(overflow: 80, rightToLeft: false, layoutRightToLeft: true, scrolled: false) == -80)
        #expect(IslandMarqueeText.restingAlignment(rightToLeft: true, layoutRightToLeft: true) == .leading)
        #expect(IslandMarqueeText.restingAlignment(rightToLeft: true, layoutRightToLeft: false) == .trailing)
        #expect(IslandMarqueeText.isRightToLeft("מוזיקה"))
        #expect(IslandMarqueeText.isRightToLeft("موسيقى"))
        #expect(!IslandMarqueeText.isRightToLeft("Spotify"))
        #expect(!IslandMarqueeText.isRightToLeft("ミュージック"))
    }
}
