import AppKit
import SwiftUI

// The live transitions of the closed Island (round 2 H, "one shared animation language"): the
// charger connect and disconnect transient, and the music face's waveform. The wings growing out
// and back is the shape's own spring morph (`IslandMorphTimeline`); what is here plays inside
// the wings. The entrances are one-shot SwiftUI animations on the shared `IslandMotion` timing,
// started when their view appears (no timer, nothing left running when the view goes). The
// ambient waveform repeats only while the music face is visible (not in Low Power Mode) as Core
// Animation layer animations at a capped frame rate, which the render server runs: no work on
// the main thread per frame. Reduce Motion: none of it plays, the content cross-fades.

/// How the battery glyph enters with the plug transient.
enum IslandBatteryEntrance: Sendable, Equatable {
    case none
    /// Charger connected: the fill sweeps up from empty in the state color, a highlight runs across it.
    case charge
    /// Charger disconnected: the bolt fades and the battery turns from green to its own color.
    case unplug
}

/// What an entrance plays, given Reduce Motion. Pure, so the Reduce Motion path is tested.
/// Timing comes from `IslandChargeSequence` and the shared `IslandMotion` spring.
struct IslandEntranceMotion: Sendable, Equatable {
    /// A shimmer runs once across the fill (which stays at the current charge).
    var sweep = false
    /// The bolt fades and scales in (connect).
    var boltIn = false
    /// The bolt is drawn at first, then fades (disconnect: the color goes from green to the state's).
    var fadeBolt = false
    /// The percentage counts up to the charge.
    var countUp = false
    var duration: Double = 0

    static let still = IslandEntranceMotion()

    static func of(_ entrance: IslandBatteryEntrance, reduceMotion: Bool) -> IslandEntranceMotion {
        guard !reduceMotion else { return .still }
        switch entrance {
        case .none: return .still
        case .charge: return IslandEntranceMotion(sweep: true, boltIn: true, countUp: true,
                                                  duration: IslandChargeSequence.shimmerSeconds)
        case .unplug: return IslandEntranceMotion(fadeBolt: true, duration: IslandChargeSequence.unplugFadeSeconds)
        }
    }
}

/// The soft light band that runs once across the battery fill on connect.
struct IslandChargeSweep: View {
    let width: CGFloat
    let duration: Double
    @State private var run = false

    var body: some View {
        LinearGradient(colors: [.white.opacity(0), .white.opacity(0.45), .white.opacity(0)],
                       startPoint: .leading, endPoint: .trailing)
            .frame(width: max(4, width * 0.5))
            .offset(x: run ? width : -width * 0.5)
            .onAppear {
                DispatchQueue.main.async { withAnimation(.easeInOut(duration: duration)) { run = true } }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The connect transient's percentage: counts up to the charge once, as it appears, laid out at
/// the width of "100%" so the wing never moves. Reduce Motion: the charge at once.
struct IslandChargeCount: View {
    let percent: Double
    let size: CGFloat
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        // The shown number is exactly the model's `shownPercent(at:)`: the tested timeline is what draws.
        let sequence = IslandChargeSequence(connect: true, percent: percent,
                                            reduceMotion: rendering.accessibility.reduceMotion)
        IslandSequenceClock(duration: IslandChargeSequence.revealStart + IslandChargeSequence.revealSeconds) { t in
            Text("\(Int(sequence.shownPercent(at: t).rounded()))%")
                .font(IslandStyle.valueFont(size))
                .monospacedDigit()
        }
        .foregroundStyle(IslandStyle.primary)
        .lineLimit(1)
        .accessibilityElement()
        .accessibilityLabel("Battery \(Int(percent.rounded())) percent")
    }
}

/// Drives a short entrance from a model timeline: hands `content` the seconds since it appeared,
/// redrawn at up to 30 Hz only until `duration`, then paused for good (nothing runs at rest).
struct IslandSequenceClock<Content: View>: View {
    let duration: Double
    @ViewBuilder let content: (Double) -> Content
    @State private var start: Date?
    @State private var finished = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: finished || start == nil)) { context in
            content(finished ? duration : start.map { context.date.timeIntervalSince($0) } ?? 0)
        }
        .onAppear {
            guard start == nil else { return }
            start = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { finished = true }
        }
    }
}

// MARK: - Music waveform

/// The music face's level bars in the wing, in the player's tint, for any app that plays: live
/// from the audio meter's levels while the meter is live, otherwise a slow, dimmer ambient
/// breathing driven only by play state and labelled as such, so it never passes for live (spec
/// H). Paused, the bars ease to a flat resting line on the shared spring; resuming eases them back.
struct IslandWaveformView: View {
    let meter: AudioLevelMeter?
    let bundleID: String?
    /// The player's output runs (false while it is paused, before the face goes).
    var playing = true
    /// The playing app's name, for VoiceOver ("Playing <title> by <artist> on <app>").
    var appName: String? = nil
    /// The track details' key (`IslandFace.mediaKey`: web audio has one but no bundle ID).
    var detailKey: String? = nil
    @Environment(\.hudRendering) private var rendering
    @Environment(\.islandNowPlaying) private var nowPlaying

    nonisolated static let barCount = 4
    nonisolated static let barWidth: CGFloat = 3
    nonisolated static let barGap: CGFloat = 2
    nonisolated static let maxHeight: CGFloat = 14
    nonisolated static let minHeight: CGFloat = 3
    /// Paused: every bar this tall, a flat line.
    nonisolated static let restingHeight: CGFloat = 2
    /// The width the wing planner budgets for the waveform (the bars are drawn at exactly this).
    nonisolated static let width: CGFloat = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barGap

    enum Mode: Sendable, Equatable {
        case live
        case ambient(animated: Bool)
    }

    /// Live only while the meter delivers real levels; ambient (still under Reduce Motion) otherwise.
    static func mode(_ state: AudioLevelMeter.State?, reduceMotion: Bool) -> Mode {
        state == .live ? .live : .ambient(animated: !reduceMotion)
    }

    /// What the bars draw: the flat line while paused, else live levels or the ambient breathing.
    static func barsMode(_ state: AudioLevelMeter.State?, playing: Bool) -> IslandMusicBarsMode {
        guard playing else { return .resting }
        return state == .live ? .live : .ambient
    }

    /// What VoiceOver reads for the bars: never "live" unless they are.
    static func accessibilityValue(_ mode: IslandMusicBarsMode, lowPower: Bool = false) -> String {
        switch mode {
        case .live: lowPower ? "Live levels paused for Low Power Mode" : "Live levels"
        case .ambient: "Ambient animation, not live"
        case .resting: "Paused"
        }
    }

    /// Bar fractions (0...1) for a level and peak (0...1 each): the middle bars react most, the
    /// outer ones less, the peak lifts alternate bars a little. Pure.
    static func barFractions(level: Double, peak: Double, count: Int = barCount) -> [Double] {
        let weights: [Double] = [0.62, 1.0, 0.84, 0.55]
        let lift = max(0, peak - level) * 0.35
        return (0..<count).map { i in
            min(max(level * weights[i % weights.count] + (i % 2 == 1 ? lift : 0), 0), 1)
        }
    }

    /// Bar heights for a level and peak. Pure.
    static func barHeights(level: Double, peak: Double, count: Int = barCount) -> [CGFloat] {
        barFractions(level: level, peak: peak, count: count).map(height(fraction:))
    }

    static func height(fraction: Double) -> CGFloat { minHeight + (maxHeight - minHeight) * CGFloat(min(max(fraction, 0), 1)) }

    /// Playing as the bars show it: the player's own word wins when an adapter has it (a pause
    /// rests the bars at once, without waiting for the output to fall silent). Pure.
    static func isPlaying(output: Bool, reported: IslandTrackInfo.State?) -> Bool {
        switch reported {
        case .playing?: true
        case .paused?, .stopped?: false
        case nil: output
        }
    }

    var body: some View {
        let detail = nowPlaying?.detail(for: detailKey ?? bundleID)
        let playing = Self.isPlaying(output: self.playing, reported: detail?.state)
        let mode = Self.barsMode(bundleID == nil ? nil : meter?.state, playing: playing)
        IslandMusicBars(meter: mode == .live ? meter : nil, bundleID: bundleID,
                        mode: mode, reduceMotion: rendering.accessibility.reduceMotion, artTint: detail?.art?.tint)
            .frame(width: Self.width, height: Self.maxHeight)
            .accessibilityElement()
            .accessibilityLabel(IslandNowPlayingDetails.spokenLabel(title: detail?.title, artist: detail?.artist,
                                                                     app: appName, playing: playing))
            .accessibilityValue(Self.accessibilityValue(mode, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
    }
}

/// What the music bars draw.
enum IslandMusicBarsMode: Sendable, Equatable {
    /// The meter's real levels.
    case live
    /// A slow breathing tied to play state only (no permission, no local signal, web audio).
    case ambient
    /// Paused: a flat resting line.
    case resting
}

/// Smooths raw bar fractions for drawing: a quick rise and a slower fall, changes smaller than a
/// dead band ignored (no jitter), and quiet passages compressed so low volume stays calm. Pure.
struct IslandBarSmoother: Sendable, Equatable {
    nonisolated static let attackSeconds: Double = 0.05
    nonisolated static let decaySeconds: Double = 0.3
    /// Changes smaller than this (fraction of the bar) are ignored.
    nonisolated static let deadBand: Double = 0.015
    /// Below this the target is compressed (x² / knee), so soft music barely moves the bars.
    nonisolated static let calmKnee: Double = 0.2

    private(set) var values: [Double]

    init(count: Int = IslandWaveformView.barCount) { values = Array(repeating: 0, count: count) }

    static func calm(_ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        return x < calmKnee ? x * x / calmKnee : x
    }

    /// Moves every value toward its target over `dt` seconds; returns the new values.
    @discardableResult mutating func step(toward targets: [Double], dt: Double, gain: Double = 1) -> [Double] {
        let dt = min(max(dt, 0), 0.1)
        for i in values.indices {
            let target = Self.calm(i < targets.count ? targets[i] : 0) * min(max(gain, 0), 1)
            let delta = target - values[i]
            guard abs(delta) >= Self.deadBand else { continue }
            let tau = delta > 0 ? Self.attackSeconds : Self.decaySeconds
            values[i] += delta * (1 - exp(-dt / tau))
        }
        return values
    }

    mutating func reset() { values = values.map { _ in 0 } }
}

/// The bars as Core Animation layers (`IslandMusicBarsView`): no SwiftUI body runs per frame.
struct IslandMusicBars: NSViewRepresentable {
    let meter: AudioLevelMeter?
    let bundleID: String?
    let mode: IslandMusicBarsMode
    let reduceMotion: Bool
    /// The album cover's color, when an adapter knows the cover (it leads the tint chain).
    var artTint: IslandMusicTint.RGB? = nil

    func makeNSView(context: Context) -> IslandMusicBarsView { IslandMusicBarsView() }

    func updateNSView(_ view: IslandMusicBarsView, context: Context) {
        // Read per frame by the view's display link, never by a SwiftUI body: the meter's 30 Hz
        // updates invalidate no view.
        if let meter {
            view.levels = { [weak meter] in meter?.levels ?? .silent }
        } else {
            view.levels = nil
        }
        // Re-read when the system colors change (the accent may be the tint).
        let bundleID = self.bundleID, artTint = self.artTint
        view.tint = { IslandMusicTint.color(for: bundleID, art: artTint) }
        view.configure(color: IslandMusicTint.color(for: bundleID, art: artTint), mode: mode, reduceMotion: reduceMotion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: IslandMusicBarsView, context: Context) -> CGSize? {
        CGSize(width: IslandWaveformView.width, height: IslandWaveformView.maxHeight)
    }
}

/// What decides whether a window shows the bars. Ordered in and on a screen, and either the
/// occlusion state says visible or the window is a non-activating panel: the Island's own panel
/// (level `.statusBar + 1`, over the menu bar and the notch) is on top of everything it would be
/// judged against, yet macOS may report its `occlusionState` without `.visible` (and then never
/// post a change), which left the bars still while music played. Pure apart from `init(window:)`.
struct IslandBarsWindowState: Sendable, Equatable {
    /// Ordered in (`isVisible`).
    var ordered: Bool
    /// On a display.
    var onScreen: Bool
    /// `occlusionState` contains `.visible`.
    var occlusionVisible: Bool
    /// A non-activating panel (the Island panel).
    var nonactivatingPanel: Bool

    var shows: Bool { ordered && onScreen && (occlusionVisible || nonactivatingPanel) }

    init(ordered: Bool, onScreen: Bool, occlusionVisible: Bool, nonactivatingPanel: Bool) {
        self.ordered = ordered
        self.onScreen = onScreen
        self.occlusionVisible = occlusionVisible
        self.nonactivatingPanel = nonactivatingPanel
    }

    @MainActor init(window: NSWindow) {
        self.init(ordered: window.isVisible && !window.isMiniaturized, onScreen: window.screen != nil,
                  occlusionVisible: window.occlusionState.contains(.visible),
                  nonactivatingPanel: window is NSPanel && window.styleMask.contains(.nonactivatingPanel))
    }
}

extension Notification.Name {
    /// An `IslandPanel` was ordered in or out (object: the panel).
    static let islandPanelDidChangeOrdering = Notification.Name("dev.qalm.island.panelDidChangeOrdering")
}

/// The layer-backed bars. Live: a display link capped at 30 fps reads the levels and sets the bar
/// heights through `IslandBarSmoother`. Ambient: repeating layer animations the render server runs
/// at 8–20 fps. Paused: the heights spring (the shared critically damped spring) to a flat line
/// and nothing runs. Everything stops when the view is hidden, its window is occluded or detached,
/// or in Low Power Mode: the bars rest at their still heights. Reduce Motion: no breathing and no
/// springs, every change a cross-fade; live levels still update (a level meter is information,
/// not decoration), unsmoothed.
final class IslandMusicBarsView: NSView {
    /// The ambient breathing's frame rate: slow motion needs few frames.
    nonisolated static let ambientFrameRate = CAFrameRateRange(minimum: 8, maximum: 20, preferred: 15)
    /// The live levels' frame rate: the meter publishes at 30 Hz, so more frames add nothing.
    nonisolated static let liveFrameRate = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
    /// Ambient rest heights (fractions of the bar height), the breathing's low point and its timing.
    nonisolated static let rest: [CGFloat] = [0.45, 0.8, 0.65, 0.4]
    nonisolated static let low: CGFloat = 0.55
    nonisolated static let period: Double = 0.9
    nonisolated static let stagger: Double = 0.18
    nonisolated static let breatheKey = "breathe"
    nonisolated static let settleKey = "settle"
    nonisolated static let fadeKey = "fade"

    private var bars: [CALayer] = []
    private(set) var mode: IslandMusicBarsMode = .ambient
    private(set) var reduceMotion = false
    private var color: NSColor?
    /// The live levels (set while live).
    var levels: (@MainActor () -> AudioLevels)?
    private var smoother = IslandBarSmoother()
    /// When live levels resumed after a pause: they rise on the shared spring's curve.
    private var resumedAt: CFTimeInterval?
    private var lastStep: CFTimeInterval?
    private var link: CADisplayLink?
    /// The live display link runs (tests: the link itself may be a fake).
    private(set) var liveRunning = false
    /// Makes the live display link (tests return nil and step by hand).
    var makeLink: @MainActor (IslandMusicBarsView) -> CADisplayLink? = { view in
        let link = view.displayLink(target: view, selector: #selector(IslandMusicBarsView.step(_:)))
        link.preferredFrameRateRange = IslandMusicBarsView.liveFrameRate
        link.add(to: .main, forMode: .common)
        return link
    }
    /// Low Power Mode, read now and on every change (tests set it).
    var lowPower: () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    /// Visibility as the view sees it, overriding the window check (tests set it).
    var isOnScreen: ((NSView) -> Bool)?
    /// The window's visibility inputs, read now (tests inject them for a real panel never ordered in).
    var windowState: @MainActor (NSWindow) -> IslandBarsWindowState = IslandBarsWindowState.init(window:)
    /// The bars can be seen: in a window that shows them, not hidden. A detached view cannot.
    var isVisibleNow: Bool {
        if let isOnScreen { return isOnScreen(self) }
        guard let window, !isHiddenOrHasHiddenAncestor else { return false }
        return windowState(window).shows
    }
    /// The clock (tests set it).
    var now: () -> CFTimeInterval = { CACurrentMediaTime() }
    /// The tint, re-read when the system colors (the accent) change.
    var tint: (@MainActor () -> NSColor)?
    /// Heights last drawn: an unchanged frame draws nothing.
    private var drawn: [CGFloat] = []
    /// Height updates committed (tests: nothing drawn while the levels are steady).
    private(set) var drawCount = 0
    private var powerObserver: NSObjectProtocol?
    /// The window's occlusion, screen and ordering observers (re-made when the view moves).
    private var windowObservers: [NSObjectProtocol] = []
    private var colorsObserver: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for _ in Self.rest {
            let bar = CALayer()
            bar.cornerRadius = IslandWaveformView.barWidth / 2
            bar.actions = ["bounds": NSNull(), "position": NSNull()]
            layer?.addSublayer(bar)
            bars.append(bar)
        }
        setHeights(stillHeights)
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        colorsObserver = NotificationCenter.default.addObserver(
            forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.systemColorsChanged() }
            }
    }

    required init?(coder: NSCoder) { nil }

    /// The accent changed: re-tint (the icon color is unaffected; `tint` decides).
    func systemColorsChanged() {
        guard let tint else { return }
        configure(color: tint(), mode: mode, reduceMotion: reduceMotion)
    }

    /// The bars' color now (tests).
    var barColor: CGColor? { bars.first?.backgroundColor }
    /// A real display link exists (tests).
    var hasLink: Bool { link != nil }

    isolated deinit {
        link?.invalidate()
        ([powerObserver, colorsObserver].compactMap { $0 } + windowObservers).forEach(NotificationCenter.default.removeObserver)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: IslandWaveformView.width, height: IslandWaveformView.maxHeight) }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            let x = CGFloat(i) * (IslandWaveformView.barWidth + IslandWaveformView.barGap)
            bar.position = CGPoint(x: x + IslandWaveformView.barWidth / 2, y: bounds.midY)
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers = []
        if let window {
            // Visibility is re-read whenever it may have changed: the occlusion state (it settles
            // after the window is ordered in), the screen, and the Island panel being ordered in
            // or out (`IslandPanel` posts it; the occlusion state alone may never report it).
            let names: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification,
                                              NSWindow.didChangeScreenNotification, .islandPanelDidChangeOrdering]
            windowObservers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
            // Added before its window is ordered in on this turn (after unlock or wake): look again.
            Task { @MainActor [weak self] in self?.refresh() }
        }
        refresh()
    }

    override func viewDidHide() { super.viewDidHide(); refresh() }
    override func viewDidUnhide() { super.viewDidUnhide(); refresh() }

    // MARK: State

    /// The heights the bars rest at in the current mode when nothing runs.
    var stillHeights: [CGFloat] {
        switch mode {
        case .resting: return bars.map { _ in IslandWaveformView.restingHeight }
        case .ambient, .live: return Self.rest.map { IslandWaveformView.maxHeight * $0 }
        }
    }

    /// The model heights now (tests).
    var barHeights: [CGFloat] { bars.map(\.bounds.height) }

    func configure(color: NSColor, mode: IslandMusicBarsMode, reduceMotion: Bool) {
        let first = self.color == nil
        let colorChanged = self.color != color
        let modeChanged = self.mode != mode
        self.color = color
        self.reduceMotion = reduceMotion
        if reduceMotion, !first, colorChanged || modeChanged {
            // Reduce Motion: every change is a cross-fade, nothing moves.
            let fade = CATransition()
            fade.type = .fade
            fade.duration = IslandMotion.crossFade
            layer?.add(fade, forKey: Self.fadeKey)
        }
        if colorChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(first || reduceMotion)
            CATransaction.setAnimationDuration(IslandMotion.crossFade)
            let cg = (mode == .ambient ? color.withAlphaComponent(0.7) : color).cgColor
            bars.forEach { $0.backgroundColor = cg }
            CATransaction.commit()
        } else if modeChanged {
            let cg = (mode == .ambient ? color.withAlphaComponent(0.7) : color).cgColor
            bars.forEach { $0.backgroundColor = cg }
        }
        if modeChanged {
            let wasResting = self.mode == .resting
            self.mode = mode
            stopAll()
            if mode == .live, wasResting { resumedAt = now() }
            if mode == .live { smoother.reset() }
            settle(to: stillHeights, animated: !first && !reduceMotion)
        }
        refresh()
    }

    /// What should run now.
    var shouldBreathe: Bool { mode == .ambient && !reduceMotion && !lowPower() && isVisibleNow }
    var shouldRunLive: Bool { mode == .live && levels != nil && !lowPower() && isVisibleNow }

    /// Starts or stops the breathing and the live link to match the state. Idempotent.
    func refresh() {
        if shouldBreathe != (runningAnimations > 0) {
            if shouldBreathe { startBreathing() } else { bars.forEach { $0.removeAnimation(forKey: Self.breatheKey) } }
        }
        if shouldRunLive != liveRunning {
            if shouldRunLive {
                liveRunning = true
                lastStep = nil
                link = makeLink(self)
            } else {
                stopLive()
                // Stopped while live (Low Power Mode, hidden, covered): rest at the still heights.
                if mode == .live {
                    smoother.reset()
                    setHeights(stillHeights)
                }
            }
        }
    }

    private func stopAll() {
        bars.forEach { $0.removeAnimation(forKey: Self.breatheKey) }
        stopLive()
    }

    private func stopLive() {
        link?.invalidate()
        link = nil
        liveRunning = false
    }

    private func startBreathing() {
        // Start after a pending settle, so the spring is never cut off.
        let settling = bars.contains { $0.animation(forKey: Self.settleKey) != nil }
        let start = now() + (settling ? Self.settleAnimation(from: 0, to: 1).duration : 0)
        for (i, bar) in bars.enumerated() {
            let breathe = CABasicAnimation(keyPath: "transform.scale.y")
            breathe.fromValue = 1
            breathe.toValue = Self.low
            breathe.duration = Self.period
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breathe.beginTime = start + Double(i) * Self.stagger
            breathe.preferredFrameRateRange = Self.ambientFrameRate
            bar.add(breathe, forKey: Self.breatheKey)
        }
    }

    /// Moves the bars to `heights`: on the shared spring (critically damped, from where they are
    /// drawn now), or at once.
    private func settle(to heights: [CGFloat], animated: Bool) {
        let from = bars.map { bar -> CGFloat in
            guard let shown = bar.presentation() else { return bar.bounds.height }
            return shown.bounds.height * CGFloat((shown.value(forKeyPath: "transform.scale.y") as? NSNumber)?.doubleValue ?? 1)
        }
        setHeights(heights)
        guard animated else {
            bars.forEach { $0.removeAnimation(forKey: Self.settleKey) }
            return
        }
        for (i, bar) in bars.enumerated() where abs(from[i] - heights[i]) > 0.25 {
            bar.add(Self.settleAnimation(from: from[i], to: heights[i]), forKey: Self.settleKey)
        }
    }

    /// The shared spring as a layer animation: `IslandMotion.contract`, no bounce.
    static func settleAnimation(from: CGFloat, to: CGFloat) -> CASpringAnimation {
        let spring = CASpringAnimation(perceptualDuration: IslandMotion.contract.duration, bounce: 0)
        spring.keyPath = "bounds.size.height"
        spring.fromValue = from
        spring.toValue = to
        spring.duration = spring.settlingDuration
        return spring
    }

    private func setHeights(_ heights: [CGFloat]) {
        guard heights != drawn else { return }
        drawn = heights
        drawCount += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (bar, height) in zip(bars, heights) {
            bar.bounds = CGRect(x: 0, y: 0, width: IslandWaveformView.barWidth, height: height)
        }
        CATransaction.commit()
    }

    // MARK: Live

    @objc func step(_ link: CADisplayLink) { advance(at: link.timestamp) }

    /// One live frame at `time`: read the levels, smooth them, set the heights. Rising after a
    /// pause, the levels follow the shared spring's curve.
    func advance(at time: CFTimeInterval) {
        guard mode == .live, let levels else { return }
        let dt = lastStep.map { time - $0 } ?? 1 / Double(Self.liveFrameRate.maximum)
        lastStep = time
        let now = levels()
        let targets = IslandWaveformView.barFractions(level: Double(now.displayLevel), peak: Double(now.displayPeak))
        let values: [Double]
        if reduceMotion {
            // Reduce Motion: the level as it is, no smoothing, no rise after a pause.
            resumedAt = nil
            values = targets.map(IslandBarSmoother.calm)
        } else {
            var gain = 1.0
            if let resumedAt {
                gain = IslandMotion.progress(at: time - resumedAt)
                if gain > 0.999 { self.resumedAt = nil }
            }
            values = smoother.step(toward: targets, dt: dt, gain: gain)
        }
        if bars.contains(where: { $0.animation(forKey: Self.settleKey) != nil }) {
            bars.forEach { $0.removeAnimation(forKey: Self.settleKey) }
        }
        setHeights(values.map(IslandWaveformView.height(fraction:)))
    }

    /// The breathing animations attached now (tests: none at rest).
    var runningAnimations: Int { bars.filter { $0.animation(forKey: Self.breatheKey) != nil }.count }
    /// The frame rate each attached breathing animation asks for (tests).
    var animationFrameRates: [CAFrameRateRange] { bars.compactMap { $0.animation(forKey: Self.breatheKey)?.preferredFrameRateRange } }
    /// The spring animations attached now (tests).
    var settleAnimations: [CASpringAnimation] { bars.compactMap { $0.animation(forKey: Self.settleKey) as? CASpringAnimation } }
    /// A Reduce Motion cross-fade is attached (tests).
    var isCrossFading: Bool { layer?.animation(forKey: kCATransition) != nil || layer?.animation(forKey: Self.fadeKey) != nil }
}

// MARK: - Tint

/// The bars' tint: the album cover's dominant color when an optional player adapter knows the
/// cover (`IslandNowPlayingDetails`; there is no public API for any other app's art), else the
/// playing app's icon's dominant color, else the accent color, else white, always lifted to read
/// on the Island's black (contrast at least 3:1, the non-text minimum). The Island is drawn dark
/// in light and dark mode alike, so the accent is resolved dark.
@MainActor enum IslandMusicTint {
    struct RGB: Sendable, Equatable {
        var r: Double, g: Double, b: Double
    }

    enum Source: Sendable, Equatable { case art, icon, accent, white }

    nonisolated static let minimumContrast: Double = 3
    nonisolated static let white = RGB(r: 1, g: 1, b: 1)

    /// Icon colors by bundle ID (nil: the icon is grey or missing). A handful of apps at most.
    private static var icons: [String: RGB?] = [:]

    /// WCAG relative luminance of an sRGB color. Pure.
    nonisolated static func luminance(_ c: RGB) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    /// Contrast ratio against pure black. Pure.
    nonisolated static func contrastOnBlack(_ c: RGB) -> Double { (luminance(c) + 0.05) / 0.05 }

    /// The color mixed toward white just enough to reach `minimumContrast` on black. Pure.
    nonisolated static func readable(_ c: RGB) -> RGB {
        var mix = 0.0
        var out = c
        while contrastOnBlack(out) < minimumContrast, mix < 1 {
            mix = min(1, mix + 0.05)
            out = RGB(r: c.r + (1 - c.r) * mix, g: c.g + (1 - c.g) * mix, b: c.b + (1 - c.b) * mix)
        }
        return out
    }

    /// The fallback chain: the cover, the icon, the accent, white; the winner made readable. Pure.
    nonisolated static func resolve(art: RGB? = nil, icon: RGB?, accent: RGB?) -> (color: RGB, source: Source) {
        if let art { return (readable(art), .art) }
        if let icon { return (readable(icon), .icon) }
        if let accent { return (readable(accent), .accent) }
        return (white, .white)
    }

    /// The tint for the playing app (nil: web audio, no one app), from its cover's color when known.
    static func color(for bundleID: String?, art: RGB? = nil) -> NSColor {
        if let art {
            let rgb = resolve(art: art, icon: nil, accent: nil).color
            return NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        }
        let icon: RGB? = bundleID.flatMap { id in
            if let hit = icons[id] { return hit }
            if IslandAppIcon.state(for: id).isLoading { return nil }   // not cached: asked again once it arrives
            let found = IslandAppIcon.image(for: id).flatMap(IslandAppIcon.dominantColor).map { RGB(r: $0.r, g: $0.g, b: $0.b) }
            if icons.count >= IslandAppIcon.capacity { icons.removeAll() }
            icons[id] = .some(found)
            return found
        }
        let rgb = resolve(icon: icon, accent: icon == nil ? accent() : nil).color
        return NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
    }

    /// The accent color as the dark Island draws it (read each time: the user may change it).
    static func accent() -> RGB? {
        var out: RGB?
        (NSAppearance(named: .darkAqua) ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
            if let c = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
                out = RGB(r: Double(c.redComponent), g: Double(c.greenComponent), b: Double(c.blueComponent))
            }
        }
        return out
    }
}

// MARK: - Icon color

extension IslandAppIcon {
    /// The icon's dominant saturated color, drawn at 24 × 24.
    static func dominantColor(_ image: NSImage) -> (r: Double, g: Double, b: Double)? {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? dominantColor(rgba: pixels) : nil
    }

    /// The dominant saturated color of premultiplied RGBA pixels: hues in 12 buckets weighted by
    /// saturation, the heaviest bucket's average, lifted to read on black. nil when the icon is
    /// grey (no bucket carries color). Pure.
    nonisolated static func dominantColor(rgba: [UInt8]) -> (r: Double, g: Double, b: Double)? {
        var weight = [Double](repeating: 0, count: 12)
        var sums = [(Double, Double, Double)](repeating: (0, 0, 0), count: 12)
        var i = 0
        while i + 3 < rgba.count {
            let a = Double(rgba[i + 3]) / 255
            if a > 0.5 {
                let r = Double(rgba[i]) / 255 / a, g = Double(rgba[i + 1]) / 255 / a, b = Double(rgba[i + 2]) / 255 / a
                let maxC = max(r, g, b), minC = min(r, g, b)
                let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
                if saturation > 0.3, maxC > 0.25 {
                    var hue: Double
                    let d = maxC - minC
                    if maxC == r { hue = (g - b) / d } else if maxC == g { hue = 2 + (b - r) / d } else { hue = 4 + (r - g) / d }
                    hue = (hue / 6).truncatingRemainder(dividingBy: 1)
                    if hue < 0 { hue += 1 }
                    let bucket = min(11, Int(hue * 12))
                    weight[bucket] += saturation
                    sums[bucket].0 += r * saturation
                    sums[bucket].1 += g * saturation
                    sums[bucket].2 += b * saturation
                }
            }
            i += 4
        }
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[best] > 1 else { return nil }
        var (r, g, b) = (sums[best].0 / weight[best], sums[best].1 / weight[best], sums[best].2 / weight[best])
        let brightest = max(r, g, b)
        if brightest < 0.75, brightest > 0 {
            let lift = 0.75 / brightest
            (r, g, b) = (min(1, r * lift), min(1, g * lift), min(1, b * lift))
        }
        return (r, g, b)
    }
}
