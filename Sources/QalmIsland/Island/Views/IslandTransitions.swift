import AppKit
import SwiftUI

// The live transitions of the closed Island (round 2 H, "one shared animation language"): the
// charger connect and disconnect transient, and the music face's waveform. The wings growing out
// and back is the shape's own spring morph (`IslandStage.animation`); what is here plays inside
// the wings. Every animation is a one-shot SwiftUI animation started when its view appears (no
// timer, nothing left running when the view goes); the ambient waveform repeats only while the
// music face is on screen. Reduce Motion: none of it plays, the content cross-fades.

/// How the battery glyph enters with the plug transient.
enum IslandBatteryEntrance: Sendable, Equatable {
    case none
    /// Charger connected: the fill sweeps up from empty in the state color, a highlight runs across it.
    case charge
    /// Charger disconnected: the bolt fades and the battery turns from green to its own color.
    case unplug
}

/// What an entrance plays, given Reduce Motion. Pure, so the Reduce Motion path is tested.
struct IslandEntranceMotion: Sendable, Equatable {
    /// The fill starts empty and grows to the charge.
    var fillFromEmpty = false
    /// A highlight runs once across the fill.
    var sweep = false
    /// The bolt is drawn at first, then fades (and the color goes from green to the state's).
    var fadeBolt = false
    var duration: Double = 0

    static let still = IslandEntranceMotion()

    static func of(_ entrance: IslandBatteryEntrance, reduceMotion: Bool) -> IslandEntranceMotion {
        guard !reduceMotion else { return .still }
        switch entrance {
        case .none: return .still
        case .charge: return IslandEntranceMotion(fillFromEmpty: true, sweep: true, duration: IslandConstants.chargeSweepSeconds)
        case .unplug: return IslandEntranceMotion(fadeBolt: true, duration: IslandConstants.unplugFadeSeconds)
        }
    }
}

/// The light band that runs once across the battery fill on connect.
struct IslandChargeSweep: View {
    let width: CGFloat
    let duration: Double
    @State private var run = false

    var body: some View {
        LinearGradient(colors: [.white.opacity(0), .white.opacity(0.65), .white.opacity(0)],
                       startPoint: .leading, endPoint: .trailing)
            .frame(width: max(4, width * 0.45))
            .offset(x: run ? width : -width * 0.45)
            .opacity(run ? 0 : 1)
            .onAppear {
                DispatchQueue.main.async { withAnimation(.easeInOut(duration: duration).delay(0.12)) { run = true } }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
        HStack(alignment: .center, spacing: IslandWaveformView.barGap) {
            ForEach(heights.indices, id: \.self) { i in
                Capsule().fill(color).frame(width: IslandWaveformView.barWidth, height: heights[i])
            }
        }
        .animation(smooth ? .linear(duration: 1 / AudioLevelMeter.publishHz) : nil, value: heights)
    }
}

/// The ambient bars: dimmer, a slow symmetric breathing with no relation to the sound.
struct IslandAmbientBars: View {
    let color: Color
    let animated: Bool
    @State private var phase = false

    private static let rest: [CGFloat] = [0.45, 0.8, 0.65, 0.4]

    var body: some View {
        HStack(alignment: .center, spacing: IslandWaveformView.barGap) {
            ForEach(Self.rest.indices, id: \.self) { i in
                Capsule()
                    .fill(color.opacity(0.7))
                    .frame(width: IslandWaveformView.barWidth, height: IslandWaveformView.maxHeight * Self.rest[i])
                    .scaleEffect(y: animated && phase ? 0.55 : 1, anchor: .center)
                    .animation(animated ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true).delay(Double(i) * 0.18)
                               : nil, value: phase)
            }
        }
        .onAppear { if animated { DispatchQueue.main.async { phase = true } } }
    }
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
