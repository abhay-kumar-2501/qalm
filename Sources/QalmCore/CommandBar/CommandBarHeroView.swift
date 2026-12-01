import SwiftUI

/// The hero answer card (design spec 3.6): two equal halves split by a hairline with a round
/// `arrow.right` badge on it; values in hero type, captions under them, footnotes
/// bottom-trailing. Value changes roll with `.numericText()` under `settle`.
struct CommandBarHeroView: View {
    let card: AnswerCard

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                half(card.leftValue, card.leftCaption)
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(width: 1)
                    .padding(.vertical, 14)
                half(card.rightValue, card.rightCaption)
            }
            Image(systemName: "arrow.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(.background.opacity(0.9)))
                .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
                .accessibilityHidden(true)
        }
        .overlay(alignment: .bottomTrailing) {
            if !card.footnotes.isEmpty {
                Text(card.footnotes.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .padding(.trailing, 14)
                    .padding(.bottom, 8)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: CommandBarLayout.heroHeight)
        .background(.quaternary.opacity(0.6),
                    in: RoundedRectangle(cornerRadius: CommandBarLayout.heroCornerRadius, style: .continuous))
        .animation(NativeMotion.resolved(NativeMotion.settle, reduceMotion: reduceMotion), value: card)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.spokenText)
        .accessibilityHint(card.footnotes.joined(separator: ", "))
    }

    private func half(_ value: String, _ caption: String) -> some View {
        VStack(spacing: 8) {
            Text(value)
                .font(NativeType.hero)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
            Text(caption)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .offset(y: -4)
    }
}
