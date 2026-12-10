import QalmCore
import SwiftUI

/// What the bezel-expanded bar says for one face: a left piece (left of the notch) and a right
/// piece (right of it), by kind of activity. Pure: derived from the face and its activity.
///
/// - charging: bolt, the percentage (counting up on connect) and the battery | time to full and watts
/// - on battery (unplug): the battery and the percentage | time remaining
/// - music: the app's icon, the bars and the app's name | Playing or Paused
/// - mic, camera, call: the app's icon, its name and a live dot | the call's timer (or "Live")
/// - timer: the ring and the label | time remaining
/// - keep awake: the glyph | "until 17:00" (the locale's time format), or "On"
/// - notice: the symbol and the title | its primary action
/// - anything else: the symbol and the title | the value
struct IslandBezelLine: Sendable, Equatable {
    enum Style: Sendable, Equatable { case charging, battery, music, call, timer, keepAwake, notice, other }

    var style: Style
    var leftText: String?
    var rightText: String?
    /// A live value on the right (a countdown, a stopwatch, a text value); `.none` when `rightText` says it.
    var rightValue: IslandFace.Value = .none
    /// The percentage counts up (the charger was just connected).
    var countUp = false
    /// The bolt before the percentage (charging).
    var bolt = false
    /// The music bars after the app's icon.
    var bars = false
    /// A live dot after the name (mic, camera, call).
    var liveDot = false

    /// What VoiceOver reads for the bar: the activity, then what each side says.
    func summary(face: IslandFace) -> String {
        var parts = [face.title]
        if let leftText, leftText != face.title { parts.append(leftText) }
        if let rightText { parts.append(rightText) }
        else if case .text(let text) = rightValue, text != face.title { parts.append(text) }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// `appName`: the app holding the mic or camera, when known. `time`: a time of day in the
    /// locale's format ("17:00", "5:00 PM").
    static func make(face: IslandFace, activity: Activity?, appName: String? = nil,
                     time: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }) -> IslandBezelLine {
        if let battery = face.battery {
            if battery.onAC || battery.charging || face.batteryEntrance == .charge {
                var right: [String] = []
                if battery.charging, let text = battery.timeText {
                    right.append(text == HUDFormat.estimatingText ? text : "\(text) to full")
                }
                if let watts = battery.adapterWatts, watts > 0 { right.append("\(Int(watts.rounded())) W") }
                return IslandBezelLine(style: .charging, leftText: battery.percentText,
                                       rightText: right.isEmpty ? nil : right.joined(separator: " · "),
                                       countUp: face.batteryEntrance == .charge,
                                       bolt: battery.charging || face.batteryEntrance == .charge)
            }
            let left = face.detail ?? battery.timeText.map { $0 == HUDFormat.estimatingText ? $0 : "\($0) left" }
            return IslandBezelLine(style: .battery, leftText: battery.percentText, rightText: left)
        }
        if face.waveform {
            return IslandBezelLine(style: .music, leftText: face.title, rightText: face.playing ? "Playing" : "Paused",
                                   bars: true)
        }
        if face.isNotice {
            return IslandBezelLine(style: .notice, leftText: face.title)
        }
        if let activity {
            if activity.kind == .privacy {
                return IslandBezelLine(style: .call, leftText: appName ?? face.title, rightValue: face.value, liveDot: true)
            }
            if activity.id == IslandContentModel.keepAwakeID {
                var right = "On"
                if case .countdown(let until) = face.value { right = "until " + time(until) }
                return IslandBezelLine(style: .keepAwake, rightText: right)
            }
            if activity.kind == .timer || activity.id.hasPrefix("timer.") || activity.id.hasPrefix("stopwatch.") {
                return IslandBezelLine(style: .timer, leftText: face.title, rightValue: face.value)
            }
        }
        // The same words twice (an idle readout's title is its value): the value alone, on the right.
        if case .text(let text) = face.value, text == face.title {
            return IslandBezelLine(style: .other, rightValue: face.value)
        }
        return IslandBezelLine(style: .other, leftText: face.title.isEmpty ? nil : face.title, rightValue: face.value)
    }
}

/// The bezel-expanded bar's content: the left piece hugging the bar's left end, the right piece
/// its right end, the notch between them, and a small chevron at the very end that opens the
/// drop-down card. Each side is framed at the bar's side width: text is cut with an ellipsis,
/// never clipped at an edge.
struct IslandBezelContent: View {
    let face: IslandFace
    let line: IslandBezelLine
    let bezel: IslandBezel
    let notchWidth: CGFloat
    var action: IslandQuickAction?
    var meter: AudioLevelMeter?
    var glyphs: Namespace.ID?
    var onOpenDetails: (@MainActor () -> Void)?
    @Environment(\.islandNowPlaying) private var nowPlaying

    private var padding: CGFloat { min(IslandConstants.bezelPadding, (bezel.side / 3).rounded(.down)) }
    private let gap: CGFloat = 6
    private let size = IslandConstants.wingFontSize

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: gap) { leading }
                .padding(.leading, padding)
                .frame(width: bezel.side, alignment: .leading)
            Color.clear.frame(width: notchWidth)
            HStack(spacing: gap) { trailing }
                .padding(.trailing, padding)
                .frame(width: bezel.side, alignment: .trailing)
        }
        .frame(height: bezel.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(line.summary(face: face))
    }

    private var symbol: some View {
        IslandSymbolView(face: face, size: size).islandGlyph(glyphs).fixedSize()
    }

    private func label(_ text: String, color: Color = IslandStyle.primary) -> some View {
        Text(text)
            .font(IslandStyle.valueFont(size))
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    @ViewBuilder private var leading: some View {
        switch line.style {
        case .charging:
            if line.bolt {
                Image(systemName: "bolt.fill")
                    .font(.system(size: size - 1, weight: .bold))
                    .foregroundStyle(IslandBatteryGlyph.color(.green))
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            if line.countUp, let percent = face.battery?.percent {
                IslandChargeCount(percent: percent, size: size).fixedSize()
            } else if let text = line.leftText {
                label(text).fixedSize()
            }
            symbol
        case .battery:
            symbol
            if let text = line.leftText { label(text).fixedSize() }
        case .music:
            symbol
            IslandWaveformView(meter: meter, bundleID: face.appBundleID, playing: face.playing, appName: face.title,
                               detailKey: face.mediaKey)
                .fixedSize()
            // The track's title when a player adapter knows it, else the app's name.
            if let text = nowPlaying?.detail(for: face.mediaKey)?.title ?? line.leftText { label(text) }
        case .call:
            symbol
            if let text = line.leftText { label(text) }
            if line.liveDot { IslandBadgeDot(tone: face.tone) }
        case .keepAwake:
            symbol
        case .timer, .notice, .other:
            symbol
            if let text = line.leftText { label(text) }
        }
    }

    @ViewBuilder private var trailing: some View {
        if line.style == .notice, let action {
            IslandActionButton(action: action, size: .mini).layoutPriority(1)
        } else if line.style == .music, line.rightText != nil {
            // The player's own word when an adapter has it, as the bars show it.
            let reported = nowPlaying?.detail(for: face.mediaKey)?.state
            label(IslandWaveformView.isPlaying(output: face.playing, reported: reported) ? "Playing" : "Paused",
                  color: IslandStyle.secondary)
        } else if let text = line.rightText {
            label(text, color: line.style == .music ? IslandStyle.secondary : IslandStyle.primary)
        } else if line.rightValue != .none {
            IslandValueView(value: line.rightValue, size: size)
        }
        if let onOpenDetails {
            Button(action: onOpenDetails) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(IslandStyle.secondary)
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Show details")
        }
    }
}
