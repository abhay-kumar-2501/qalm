import QalmCore
import SwiftUI

/// An activity's SF Symbol in its tint, with a progress ring when the glyph carries one.
struct IslandActivityGlyphView: View {
    let glyph: ActivityGlyph
    var size: CGFloat = IslandConstants.glyphSize
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        ZStack {
            if let progress = glyph.progress {
                Circle()
                    .stroke(HUDColor.divider(rendering.accessibility), lineWidth: HUDMetrics.gaugeStroke)
                Circle()
                    .trim(from: 0, to: min(max(progress, 0), 1))
                    .stroke(glyph.tint.color, style: StrokeStyle(lineWidth: HUDMetrics.gaugeStroke, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(HUDMotion.resolved(.sweep, for: rendering.accessibility), value: progress)
                Image(systemName: glyph.symbol)
                    .font(HUDFont.micro).imageScale(.small)
                    .foregroundStyle(glyph.tint.color)
            } else {
                Image(systemName: glyph.symbol)
                    .font(HUDFont.body)
                    .foregroundStyle(glyph.tint.color)
            }
        }
        .frame(width: size + 4, height: size + 4)
        .accessibilityHidden(true)
    }
}

/// The idle battery glyph: a 12 pt ring filled to the charge, with a bolt while charging.
/// Accent while fine, caution at 20 % and below, warning at 10 % and below (with ▲ / ✕ under
/// Differentiate Without Colour through the ring's accessibility value).
struct IslandBatteryRing: View {
    let percent: Double?
    let charging: Bool
    @Environment(\.hudRendering) private var rendering

    static func tint(percent: Double?) -> HUDTint {
        guard let percent else { return .muted }
        if percent <= 10 { return .warning }
        if percent <= 20 { return .caution }
        return .accent
    }

    var body: some View {
        let size = IslandConstants.batteryRingSize
        let fraction = (percent ?? 0) / 100
        let tint = Self.tint(percent: percent)
        ZStack {
            Circle().stroke(HUDColor.divider(rendering.accessibility), lineWidth: HUDMetrics.gaugeStroke)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(tint.color, style: StrokeStyle(lineWidth: HUDMetrics.gaugeStroke, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if charging {
                Image(systemName: "bolt.fill")
                    .font(HUDFont.micro).imageScale(.small)
                    .foregroundStyle(HUDColor.textPrimary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery")
        .accessibilityValue(percent.map { "\(Int($0.rounded())) percent\(charging ? ", charging" : "")" } ?? "unknown")
    }
}

/// The idle core-bars glyph: ten thin vertical bars, 10 pt tall, one per core (the first ten).
/// Core has no `HUDCoreBars` yet, so the Island draws its own from the tokens.
struct IslandCoreBars: View {
    let loads: [Double]
    static let barWidth: CGFloat = 2
    static let gap: CGFloat = 1
    @Environment(\.hudRendering) private var rendering

    static func heights(_ loads: [Double], count: Int = IslandConstants.coreBarCount,
                        height: CGFloat = IslandConstants.coreBarHeight) -> [CGFloat] {
        (0..<count).map { index in
            guard index < loads.count, loads[index].isFinite else { return 0 }
            return CGFloat(min(max(loads[index], 0), 100) / 100) * height
        }
    }

    var body: some View {
        let height = IslandConstants.coreBarHeight
        HStack(alignment: .bottom, spacing: Self.gap) {
            ForEach(Array(Self.heights(loads).enumerated()), id: \.offset) { _, barHeight in
                ZStack(alignment: .bottom) {
                    Rectangle().fill(HUDColor.divider(rendering.accessibility))
                    Rectangle().fill(HUDColor.accent).frame(height: max(barHeight, 1))
                }
                .frame(width: Self.barWidth, height: height)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU cores")
        .accessibilityValue(loads.isEmpty ? "unknown"
                            : "average \(Int((loads.reduce(0, +) / Double(loads.count)).rounded())) percent")
    }
}

/// A collapsed readout: text, level bar, countdown, stopwatch. Countdowns use
/// `Text(timerInterval:)` and `Text(_:style: .timer)`, which the system updates without an app timer.
struct IslandReadoutView: View {
    let readout: ActivityReadout
    var count: Int = 1
    var font: Font = HUDFont.body
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        HStack(spacing: 4) {
            switch readout {
            case .none:
                EmptyView()
            case .text(let text):
                Text(String(text.prefix(Activity.maxReadoutCharacters)))
                    .font(font).monospacedDigit()
                    .foregroundStyle(HUDColor.textPrimary)
                    .contentTransition(HUDMotion.allowsDecorativeMotion(rendering.accessibility) ? .numericText() : .identity)
            case .level(let level):
                HUDBarGauge(level: level)
            case .countdown(let until):
                let start = min(Date(), until)
                Text(timerInterval: start...until, countsDown: true)
                    .font(font).monospacedDigit()
                    .foregroundStyle(HUDColor.textPrimary)
            case .stopwatch(let since):
                Text(since, style: .timer)
                    .font(font).monospacedDigit()
                    .foregroundStyle(HUDColor.textPrimary)
            }
            if count > 1 {
                Text("×\(count)")
                    .font(HUDFont.micro).monospacedDigit()
                    .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }
}

/// A 5 pt badge dot in the activity's tint.
struct IslandBadgeDot: View {
    let tint: HUDTint
    var body: some View {
        Circle().fill(tint.color)
            .frame(width: IslandConstants.badgeDiameter, height: IslandConstants.badgeDiameter)
            .accessibilityHidden(true)
    }
}

/// The idle glyph for one wing.
struct IslandIdleGlyphView: View {
    let glyph: IslandIdleGlyph
    let content: IslandContentModel

    var body: some View {
        switch glyph {
        case .battery: IslandBatteryRing(percent: content.batteryPercent, charging: content.isCharging)
        case .coreBars: IslandCoreBars(loads: content.coreLoads)
        case .none: EmptyView()
        }
    }
}

// MARK: - Island environment and motion

extension View {
    /// The root environment of every Island surface: the HUD rendering state, and a pinned dark
    /// colour scheme. `HUDColor` follows the colour scheme, and the Island must stay dark so it
    /// merges with the notch whatever the system appearance.
    func islandEnvironment(_ hud: HUDEnvironment) -> some View {
        hudEnvironment(hud).environment(\.colorScheme, .dark)
    }

    /// Finite motion for the primary activity's glyph: one ripple when a new activity takes the
    /// Island (two rings when urgent), then a bounded breath group. Both come from the HUD kit,
    /// so Reduce Motion and the breathing setting apply and nothing repeats forever.
    func islandPresence(_ entry: IslandEntry) -> some View {
        let urgent = entry.activity.urgency == .urgent
        let kind: HUDMotion.BreathKind = urgent ? .waiting : (entry.activity.lifetime == .ongoing ? .working : .resting)
        return hudRipple(trigger: entry.id, rings: urgent ? 2 : 1, tint: entry.activity.glyph.tint)
            .hudBreath(kind, trigger: entry.id)
    }
}
