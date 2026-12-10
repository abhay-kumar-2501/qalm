import SwiftUI

/// The press mark before a level's value: "+" or "−" for the key just pressed, an up-to-line
/// arrow at the top. Always the same slot wide (nothing moves when it fades). Reduce Motion: it
/// swaps at once instead of fading.
struct IslandLevelMarkView: View {
    let mark: IslandLevelMark?
    var size: CGFloat = IslandConstants.wingFontSize
    @Environment(\.hudRendering) private var rendering

    /// The fade between marks; none under Reduce Motion.
    static func animation(reduceMotion: Bool) -> Animation? { reduceMotion ? nil : .easeOut(duration: 0.18) }

    var body: some View {
        ZStack {
            switch mark {
            case .up: Text("+")
            case .down: Text("\u{2212}")
            case .max: Image(systemName: "arrow.up.to.line.compact")
            case nil: EmptyView()
            }
        }
        .font(IslandStyle.levelFont(size * 0.85))
        .foregroundStyle(IslandStyle.levelTint.opacity(0.8))
        .frame(width: IslandConstants.levelMarkSlot)
        .animation(Self.animation(reduceMotion: rendering.accessibility.reduceMotion), value: mark)
        .accessibilityHidden(true)
    }
}
