import AppKit
import SwiftUI

// The live transitions of the closed Island (round 2 H, "one shared animation language"): the
// charger connect and disconnect transient, and the music face's waveform. The wings growing out
// and back is the shape's own spring morph (`IslandStage.animation`); what is here plays inside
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

/// The music face's level bars in the wing, in the player's color: live from the audio meter's
/// levels while the meter is live, otherwise a slow, dimmer ambient breathing driven only by play
/// state, labelled as such, so it never passes for live (spec H).
struct IslandWaveformView: View {
    let meter: AudioLevelMeter?
    let bundleID: String?
    @Environment(\.hudRendering) private var rendering

    nonisolated static let barCount = 4
    nonisolated static let barWidth: CGFloat = 3
    nonisolated static let barGap: CGFloat = 2
    nonisolated static let maxHeight: CGFloat = 14
    nonisolated static let minHeight: CGFloat = 3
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

    /// Bar heights for a level and peak (0...1 each): the middle bars react most, the outer ones
    /// less, the peak lifts alternate bars a little. Pure.
    static func barHeights(level: Double, peak: Double, count: Int = barCount) -> [CGFloat] {
        let weights: [Double] = [0.62, 1.0, 0.84, 0.55]
        let lift = max(0, peak - level) * 0.35
        return (0..<count).map { i in
            let w = weights[i % weights.count]
            let v = min(max(level * w + (i % 2 == 1 ? lift : 0), 0), 1)
            return minHeight + (maxHeight - minHeight) * CGFloat(v)
        }
    }

    var body: some View {
        let color = IslandAppIcon.themeColor(for: bundleID)
        let mode = Self.mode(bundleID == nil ? nil : meter?.state, reduceMotion: rendering.accessibility.reduceMotion)
        Group {
            switch mode {
            case .live:
                if let meter { IslandLiveBars(meter: meter, color: color, smooth: !rendering.accessibility.reduceMotion) }
            case .ambient(let animated):
                IslandAmbientBars(color: color, animated: animated)
            }
        }
        .frame(width: Self.width, height: Self.maxHeight)
        .accessibilityElement()
        .accessibilityLabel("Playing")
        .accessibilityValue(mode == .live ? "Live levels" : "Ambient animation, not live")
    }
}

/// The live bars: the only view that reads the meter's levels, so the 30 Hz updates redraw these
/// four bars and nothing else.
struct IslandLiveBars: View {
    let meter: AudioLevelMeter
    let color: Color
    let smooth: Bool

    var body: some View {
        let levels = meter.levels
        let heights = IslandWaveformView.barHeights(level: Double(levels.displayLevel), peak: Double(levels.displayPeak))
        // No per-tick animation: the levels are already smoothed, and an animation on every 30 Hz
        // tick would only add frames to render.
        HStack(alignment: .center, spacing: IslandWaveformView.barGap) {
            ForEach(heights.indices, id: \.self) { i in
                Capsule().fill(color).frame(width: IslandWaveformView.barWidth, height: heights[i])
            }
        }
    }
}

/// The ambient bars: dimmer, a slow symmetric breathing with no relation to the sound. Drawn as
/// Core Animation layers whose repeating animation the render server runs, so a whole song costs
/// the main thread nothing per frame.
struct IslandAmbientBars: NSViewRepresentable {
    let color: Color
    let animated: Bool

    /// Rest heights (fractions of the bar height), the breathing's low point and its timing.
    nonisolated static let rest: [CGFloat] = [0.45, 0.8, 0.65, 0.4]
    nonisolated static let low: CGFloat = 0.55
    nonisolated static let period: Double = 0.9
    nonisolated static let stagger: Double = 0.18

    func makeNSView(context: Context) -> IslandAmbientBarsView { IslandAmbientBarsView() }

    func updateNSView(_ view: IslandAmbientBarsView, context: Context) {
        view.configure(color: NSColor(color).withAlphaComponent(0.7), animated: animated)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: IslandAmbientBarsView, context: Context) -> CGSize? {
        CGSize(width: IslandWaveformView.width, height: IslandWaveformView.maxHeight)
    }
}

/// The layer-backed view behind `IslandAmbientBars`. The breathing runs only while it is wanted
/// and can be seen: in a window, not hidden, the window visible, and not in Low Power Mode; any
/// of those failing removes the animations so the bars rest at their still heights and the
/// render server does nothing. The animations ask for a low frame rate (they are slow).
final class IslandAmbientBarsView: NSView {
    /// The breathing's frame rate: slow motion needs few frames.
    nonisolated static let frameRate = CAFrameRateRange(minimum: 8, maximum: 20, preferred: 15)

    private var bars: [CALayer] = []
    /// What the face asks for (false while paused or under Reduce Motion).
    private var wanted = false
    /// Low Power Mode, read now and on every change (tests set it).
    var lowPower: () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    /// Visibility as the view sees it (tests set it; a detached view counts as not visible).
    var isOnScreen: (NSView) -> Bool = { view in
        guard let window = view.window, !view.isHiddenOrHasHiddenAncestor else { return false }
        return window.occlusionState.contains(.visible)
    }
    private var powerObserver: NSObjectProtocol?
    private var occlusionObserver: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for _ in IslandAmbientBars.rest {
            let bar = CALayer()
            bar.cornerRadius = IslandWaveformView.barWidth / 2
            layer?.addSublayer(bar)
            bars.append(bar)
        }
        powerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
    }

    required init?(coder: NSCoder) { nil }

    isolated deinit {
        [powerObserver, occlusionObserver].compactMap { $0 }.forEach(NotificationCenter.default.removeObserver)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: IslandWaveformView.width, height: IslandWaveformView.maxHeight) }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            let height = IslandWaveformView.maxHeight * IslandAmbientBars.rest[i]
            let x = CGFloat(i) * (IslandWaveformView.barWidth + IslandWaveformView.barGap)
            bar.bounds = CGRect(x: 0, y: 0, width: IslandWaveformView.barWidth, height: height)
            bar.position = CGPoint(x: x + IslandWaveformView.barWidth / 2, y: bounds.midY)
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = window.map { window in
            NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
        }
        refresh()
    }

    override func viewDidHide() { super.viewDidHide(); refresh() }
    override func viewDidUnhide() { super.viewDidUnhide(); refresh() }

    func configure(color: NSColor, animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bars.forEach { $0.backgroundColor = color.cgColor }
        CATransaction.commit()
        wanted = animated
        refresh()
    }

    /// Whether the breathing should run now.
    var shouldAnimate: Bool { wanted && !lowPower() && isOnScreen(self) }

    /// Starts or rests the breathing to match `shouldAnimate`. Idempotent.
    func refresh() {
        let run = shouldAnimate
        guard run != (runningAnimations > 0) else { return }
        if run {
            let now = CACurrentMediaTime()
            for (i, bar) in bars.enumerated() {
                let breathe = CABasicAnimation(keyPath: "transform.scale.y")
                breathe.fromValue = 1
                breathe.toValue = IslandAmbientBars.low
                breathe.duration = IslandAmbientBars.period
                breathe.autoreverses = true
                breathe.repeatCount = .infinity
                breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                breathe.beginTime = now + Double(i) * IslandAmbientBars.stagger
                breathe.preferredFrameRateRange = Self.frameRate
                bar.add(breathe, forKey: "breathe")
            }
        } else {
            bars.forEach { $0.removeAnimation(forKey: "breathe") }
        }
    }

    /// The breathing animations attached now (tests: none at rest).
    var runningAnimations: Int { bars.filter { $0.animation(forKey: "breathe") != nil }.count }
    /// The frame rate each attached animation asks for (tests).
    var animationFrameRates: [CAFrameRateRange] { bars.compactMap { $0.animation(forKey: "breathe")?.preferredFrameRateRange } }
}

// MARK: - Theme color

extension IslandAppIcon {
    private static var colors: [String: Color] = [:]

    /// The player's color for the waveform: its icon's dominant color, else the accent color.
    /// Computed once per app (a handful at most).
    static func themeColor(for bundleID: String?) -> Color {
        guard let bundleID else { return .accentColor }
        if let hit = colors[bundleID] { return hit }
        let color = image(for: bundleID).flatMap(dominantColor).map {
            Color(red: $0.r, green: $0.g, blue: $0.b)
        } ?? .accentColor
        if colors.count >= capacity { colors.removeAll() }
        colors[bundleID] = color
        return color
    }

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
