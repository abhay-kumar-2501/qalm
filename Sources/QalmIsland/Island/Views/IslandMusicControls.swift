import SwiftUI

/// The expanded music card's text: the track's title over "artist · app" when the track is known,
/// else the app's name over the face's own line. Pure; the strings are untrusted (a web page can
/// set them) and only ever drawn as plain text.
enum IslandMusicCardText {
    static func title(detail: IslandNowPlayingDetails.Detail?, app: String) -> String {
        detail?.title ?? app
    }

    static func subtitle(detail: IslandNowPlayingDetails.Detail?, app: String, fallback: String?) -> String? {
        guard detail?.title != nil else { return fallback }
        let parts = [detail?.artist, app.isEmpty ? nil : app].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The expanded music card's bottom row: the track's progress (elapsed, bar, remaining, in
/// monospaced digits) and the player's own transport buttons (only those it supports).
///
/// - The bar redraws once a second only while this card is on screen and the track plays
///   (a `TimelineView` that exists only here): collapsed or paused, nothing ticks.
/// - Dragging the bar seeks, only where the player allows it (`canSeek`).
struct IslandMusicControlsRow: View {
    let nowPlaying: IslandNowPlayingDetails
    let key: String
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let controls = nowPlaying.controls(for: key)
        let playing = nowPlaying.isPlaying(key) ?? false
        HStack(spacing: 4) {
            progress
            ForEach(controls, id: \.self) { control in
                IslandTransportButton(control: control, playing: playing,
                                      reduceMotion: rendering.accessibility.reduceMotion) {
                    nowPlaying.perform(control, for: key)
                }
            }
        }
    }

    @ViewBuilder private var progress: some View {
        if let now = nowPlaying.progress(for: key, at: Date()) {
            if now.playing {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    IslandProgressBar(progress: nowPlaying.progress(for: key, at: context.date) ?? now) { fraction in
                        nowPlaying.seek(key, toFraction: fraction)
                    }
                }
            } else {
                IslandProgressBar(progress: now) { fraction in nowPlaying.seek(key, toFraction: fraction) }
            }
        } else {
            Spacer(minLength: 0)
        }
    }
}

/// Elapsed time, the bar, remaining time. Seekable: drag (or VoiceOver's adjust) to move.
struct IslandProgressBar: View {
    let progress: IslandMusicProgress
    let seek: (Double) -> Void
    @State private var dragFraction: Double?

    nonisolated static let barHeight: CGFloat = 4
    /// VoiceOver's adjust step.
    nonisolated static let adjustSeconds: Double = 10

    var body: some View {
        let fraction = dragFraction ?? progress.fraction
        HStack(spacing: 6) {
            time(dragFraction.map { IslandMusicProgress.clock($0 * progress.duration) } ?? progress.elapsedText)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(IslandStyle.secondary.opacity(0.35))
                    Capsule().fill(IslandStyle.primary).frame(width: max(Self.barHeight, proxy.size.width * fraction))
                }
                .frame(height: Self.barHeight)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(progress.seekable ? drag(width: proxy.size.width) : nil)
            }
            time(progress.remainingText)
        }
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(progress.elapsedText) of \(IslandMusicProgress.clock(progress.duration))")
        .accessibilityAdjustableAction { direction in
            guard progress.seekable, progress.duration > 0 else { return }
            let step = Self.adjustSeconds / progress.duration
            switch direction {
            case .increment: seek(min(1, progress.fraction + step))
            case .decrement: seek(max(0, progress.fraction - step))
            @unknown default: break
            }
        }
    }

    private func time(_ text: String) -> some View {
        Text(text)
            .font(Font(IslandText.lineFont as CTFont))
            .monospacedDigit()
            .foregroundStyle(IslandStyle.secondary)
            .lineLimit(1)
            .fixedSize()
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in dragFraction = Self.fraction(x: value.location.x, width: width) }
            .onEnded { value in
                seek(Self.fraction(x: value.location.x, width: width))
                dragFraction = nil
            }
    }

    /// Where a point on the bar is, 0...1. Pure.
    nonisolated static func fraction(x: CGFloat, width: CGFloat) -> Double {
        guard width > 0, x.isFinite else { return 0 }
        return Double(min(max(x / width, 0), 1))
    }
}

/// Previous, play/pause or next: a 28 pt target, pressed feedback (scale and dim; dim only under
/// Reduce Motion), and play and pause morphing into each other (a cross-fade under Reduce Motion).
struct IslandTransportButton: View {
    let control: IslandMediaControl
    let playing: Bool
    let reduceMotion: Bool
    let action: () -> Void

    nonisolated static let hitSide: CGFloat = 28

    nonisolated static func symbol(_ control: IslandMediaControl, playing: Bool) -> String {
        switch control {
        case .previous: "backward.fill"
        case .playPause: playing ? "pause.fill" : "play.fill"
        case .next: "forward.fill"
        }
    }

    /// What VoiceOver reads.
    nonisolated static func label(_ control: IslandMediaControl, playing: Bool) -> String {
        switch control {
        case .previous: "Previous track"
        case .playPause: playing ? "Pause" : "Play"
        case .next: "Next track"
        }
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: Self.symbol(control, playing: playing))
                .font(.system(size: control == .playPause ? 15 : 12, weight: .semibold))
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                .animation(.easeInOut(duration: IslandMotion.crossFade), value: playing)
                .frame(width: Self.hitSide, height: Self.hitSide)
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandPressStyle(reduceMotion: reduceMotion))
        .accessibilityLabel(Self.label(control, playing: playing))
    }
}

/// Pressed: a little smaller and dimmer, springing back on release (dim only under Reduce Motion).
struct IslandPressStyle: ButtonStyle {
    let reduceMotion: Bool

    nonisolated static func scale(pressed: Bool, reduceMotion: Bool) -> CGFloat { pressed && !reduceMotion ? 0.86 : 1 }
    nonisolated static func opacity(pressed: Bool) -> Double { pressed ? 0.55 : 1 }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(IslandStyle.primary)
            .scaleEffect(Self.scale(pressed: configuration.isPressed, reduceMotion: reduceMotion))
            .opacity(Self.opacity(pressed: configuration.isPressed))
            .animation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0.3), value: configuration.isPressed)
    }
}
