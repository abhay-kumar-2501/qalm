import Foundation
import QalmCore
import SwiftUI

/// The battery as the Island draws it: everything comes from read-only sensor metrics and the
/// system's power state (`PowerStateProviding`: AC or battery, Low Power Mode). Pure, so the
/// color priority and the fill are unit-tested.
struct IslandBatteryState: Sendable, Equatable {
    /// 0...100, nil while unknown.
    var percent: Double?
    var charging = false
    var onAC = false
    var lowPowerMode = false
    /// The system reports the battery critical (`power.critical` showing).
    var critical = false
    /// Seconds to full while charging, remaining on battery.
    var timeRemaining: TimeInterval?
    /// macOS is still estimating the time (shown as "Estimating…", never an older value).
    var timeEstimating = false
    var adapterWatts: Double?
    var systemWatts: Double?
    var cycles: Int?
    /// 0...100.
    var health: Double?

    enum Tint: Sendable, Equatable { case red, yellow, green, white }
    enum Overlay: Sendable, Equatable { case none, bolt, plug }

    /// Very low ≤ 10 %.
    static let veryLow: Double = 10
    /// Low on battery < 20 %: white with a thin red-tinted fill edge.
    static let low: Double = 20

    /// Priority: red when very low or critical, yellow in Low Power Mode, green on AC (charging,
    /// held or full), white on battery.
    var tint: Tint {
        if critical || (percent.map { $0 <= Self.veryLow } ?? false) { return .red }
        if lowPowerMode { return .yellow }
        if onAC || charging { return .green }
        return .white
    }

    /// Low on battery: the white fill gets a red-tinted leading edge.
    var lowEdge: Bool { tint == .white && (percent.map { $0 < Self.low } ?? false) }

    /// 0...1, proportional to the exact percentage.
    var fillFraction: Double {
        guard let percent, percent.isFinite else { return 0 }
        return min(max(percent / 100, 0), 1)
    }

    /// A bolt while charging; a plug on AC but not charging (optimised hold or full).
    var overlay: Overlay {
        if charging { return .bolt }
        if onAC { return .plug }
        return .none
    }

    /// "82%".
    var percentText: String? { percent.map { "\(Int($0.rounded()))%" } }

    /// "26 min", "1 h 20 min" to full or remaining when known; "Estimating…" while macOS estimates.
    var timeText: String? {
        // On AC but not charging (held or full) there is no time to show.
        guard charging || !onAC else { return nil }
        if let seconds = timeRemaining, seconds.isFinite, seconds > 0 { return HUDFormat.durationText(seconds: seconds) }
        return timeEstimating ? HUDFormat.estimatingText : nil
    }

    /// "Charging · 26 min to full", "On AC power", "On battery · 3 h 5 min left", with Low Power Mode.
    var stateText: String {
        var text = charging ? "Charging" : onAC ? (fillFraction >= 1 ? "Charged" : "On AC power") : "On battery"
        if let time = timeText {
            if time == HUDFormat.estimatingText { text += " · \(time)" }
            else { text += charging ? " · \(time) to full" : onAC ? "" : " · \(time) left" }
        }
        if lowPowerMode { text += " · Low Power Mode" }
        return text
    }

    /// Adapter, live draw, cycles and health, as far as they are known.
    var detailLine: String? {
        var parts: [String] = []
        if onAC, let watts = adapterWatts { parts.append("\(Int(watts.rounded())) W adapter") }
        if let watts = systemWatts { parts.append(String(format: "Using %.1f W", watts)) }
        if let cycles { parts.append("\(cycles) cycles") }
        if let health { parts.append("Health \(Int(health.rounded()))%") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// A custom battery: rounded body, terminal nub, a fill proportional to the exact percentage
/// that glides as it changes, a bolt while charging or a plug on AC. On plug-in the bolt sparks
/// once, then stays still.
struct IslandBatteryGlyph: View {
    let state: IslandBatteryState
    var height: CGFloat = 11
    /// Spark once when the glyph appears (the plug-in peek).
    var sparkOnAppear = false
    @Environment(\.hudRendering) private var rendering
    @State private var spark = 0

    static func color(_ tint: IslandBatteryState.Tint) -> Color {
        switch tint {
        case .red: Color(red: 1, green: 0.27, blue: 0.23)
        case .yellow: Color(red: 1, green: 0.84, blue: 0.04)
        case .green: Color(red: 0.2, green: 0.84, blue: 0.29)
        case .white: .white
        }
    }

    /// The glyph's whole width at `height`: the body, the gap and the terminal nub, as drawn.
    nonisolated static func width(height: CGFloat) -> CGFloat { height * (2.05 + 0.07 + 0.13) }

    var body: some View {
        let bodyWidth = height * 2.05
        let nub = CGSize(width: height * 0.13, height: height * 0.38)
        let inset = height * 0.14
        let tint = Self.color(state.tint)
        let innerWidth = bodyWidth - 2 * inset
        HStack(spacing: height * 0.07) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height * 0.3, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.45), lineWidth: max(1, height * 0.09))
                RoundedRectangle(cornerRadius: height * 0.18, style: .continuous)
                    .fill(tint)
                    .overlay(alignment: .trailing) {
                        if state.lowEdge {
                            Rectangle().fill(Self.color(.red).opacity(0.8)).frame(width: max(1, height * 0.1))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: height * 0.18, style: .continuous))
                    .frame(width: max(state.fillFraction > 0 ? height * 0.12 : 0, innerWidth * state.fillFraction))
                    .padding(inset)
                    .animation(rendering.accessibility.reduceMotion ? nil : .easeInOut(duration: 0.6),
                               value: state.fillFraction)
                overlay.frame(width: bodyWidth, height: height)
            }
            .frame(width: bodyWidth, height: height)
            UnevenRoundedRectangle(bottomTrailingRadius: nub.width, topTrailingRadius: nub.width)
                .fill(Color.white.opacity(0.45))
                .frame(width: nub.width, height: nub.height)
        }
        .onAppear {
            guard sparkOnAppear, !rendering.accessibility.reduceMotion else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { spark += 1 }
        }
        .onChange(of: state.onAC) { _, onAC in
            if onAC, !rendering.accessibility.reduceMotion { spark += 1 }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery")
        .accessibilityValue([state.percentText, state.stateText].compactMap { $0 }.joined(separator: ", "))
    }

    @ViewBuilder private var overlay: some View {
        switch state.overlay {
        case .none:
            EmptyView()
        case .bolt:
            Image(systemName: "bolt.fill")
                .font(.system(size: height * 0.82, weight: .heavy))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.9), radius: 0.6)
                .symbolEffect(.bounce.up, options: .nonRepeating, value: spark)
        case .plug:
            Image(systemName: "powerplug.fill")
                .font(.system(size: height * 0.72, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.9), radius: 0.6)
        }
    }
}
