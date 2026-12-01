import QalmCore
import SwiftUI

// Small shared pieces of the secondary page heroes: the selection treatment of a selectable part
// (spec 2.2: a 2 pt accent ring) and a wrapping row layout for legends and chips.

/// Makes a part of a hero selectable: tap selects its metric, the selected part wears the 2 pt
/// accent ring, VoiceOver reads one button with `spoken` and offers "Show details".
struct HeroSelectable: ViewModifier {
    var selected: Bool
    var spoken: String
    var cornerRadius: CGFloat
    var inset: EdgeInsets
    var onSelect: () -> Void

    func body(content: Content) -> some View {
        content
            .padding(inset)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(named: "Show details", onSelect)
    }
}

extension View {
    /// A selectable part of a hero (see `HeroSelectable`). Adds 3 pt of padding all round (or
    /// `inset`) so the ring never shifts the layout when it appears.
    func heroSelectable(_ selected: Bool, spoken: String, cornerRadius: CGFloat = 6,
                        inset: EdgeInsets = EdgeInsets(top: 3, leading: 3, bottom: 3, trailing: 3),
                        onSelect: @escaping () -> Void) -> some View {
        modifier(HeroSelectable(selected: selected, spoken: spoken, cornerRadius: cornerRadius, inset: inset,
                                onSelect: onSelect))
    }

    /// Makes a container (a list whose rows keep their own accessibility elements) selectable:
    /// tap, the accent ring and a "Show details" action, without hiding its children.
    func heroSelectableContainer(_ selected: Bool, cornerRadius: CGFloat = 6, onSelect: @escaping () -> Void) -> some View {
        padding(3)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: "Show details", onSelect)
    }
}

/// Lays its children out left to right and wraps to a new line when the next one does not fit
/// (legends, fact rows and chips). Lines are leading-aligned.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4

    /// Positions for `sizes` in `width` (nil or infinite is one line), and the bounding size.
    static func arrange(_ sizes: [CGSize], width: CGFloat?, spacing: CGFloat, lineSpacing: CGFloat)
        -> (positions: [CGPoint], size: CGSize) {
        let limit = (width?.isFinite ?? false) ? width! : .infinity
        var positions: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for size in sizes {
            if x > 0, x + size.width > limit {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            positions.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return (positions, CGSize(width: maxX, height: sizes.isEmpty ? 0 : y + lineHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return Self.arrange(sizes, width: proposal.width, spacing: spacing, lineSpacing: lineSpacing).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let arranged = Self.arrange(sizes, width: bounds.width, spacing: spacing, lineSpacing: lineSpacing)
        for (subview, point) in zip(subviews, arranged.positions) {
            subview.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }
}
