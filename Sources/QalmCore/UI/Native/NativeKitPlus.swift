import AppKit
import SwiftUI

// Type and colour roles for the command bar, Windows, Control, Clipboard and Capture panels
// (design spec 2.1–2.3). Adds to `NativeUI.swift`; replaces nothing.

/// Text styles by role. System font only; the two display sizes are the only fixed numbers.
public enum NativeType {
    /// The command bar's search field (22 pt regular).
    public static let field = Font.system(size: 22)
    /// Answer card values and the colour card hex.
    public static let hero = Font.system(size: 34, weight: .medium).monospacedDigit()
    /// Search fields of the Clipboard, Switcher and Picker panels.
    public static let panelField = Font.title3
    public static let rowTitle = Font.body
    public static let sectionHeader = Font.caption.weight(.semibold)
    public static let meta = Font.caption.monospacedDigit()
    public static let keyHint = Font.callout
    public static let code = Font.system(size: 12, design: .monospaced)
}

/// Spacing and sizes shared by the five panels.
public enum NativeKitMetrics {
    /// Command bar glass radius.
    public static let commandBarCornerRadius: CGFloat = 24
    /// Selected row and well radius inside lists.
    public static let listRowCornerRadius: CGFloat = 10
    /// Inset of lists from the panel edge (concentric with the panel radius).
    public static let listInset: CGFloat = 6
    public static let tileCornerRadius: CGFloat = 8
    /// Action bar height (same as `PanelFooter`).
    public static let actionBarHeight: CGFloat = 36
    public static let sectionHeaderHeight: CGFloat = 24
    /// Smallest hit target.
    public static let minHitTarget: CGFloat = 28
}

/// The selection fill (spec 2.2): primary at 9 % (light) or 14 % (dark); under Increase
/// Contrast the system selected-content colour with white text.
public struct NativeSelectionBackground: ViewModifier {
    public var selected: Bool
    public var cornerRadius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    public init(selected: Bool, cornerRadius: CGFloat = NativeKitMetrics.listRowCornerRadius) {
        self.selected = selected
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let high = contrast == .increased
        content
            .foregroundStyle(selected && high ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
            .background {
                if selected {
                    shape.fill(high ? Color(nsColor: .selectedContentBackgroundColor)
                                    : Color.primary.opacity(scheme == .dark ? 0.14 : 0.09))
                }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The fill colour for a selected row (offscreen renders, AppKit drawing).
    public static func fill(dark: Bool, increasedContrast: Bool) -> Color {
        increasedContrast ? Color(nsColor: .selectedContentBackgroundColor) : Color.primary.opacity(dark ? 0.14 : 0.09)
    }
}

public extension View {
    /// The shared selection fill at the list row radius.
    func nativeSelection(_ selected: Bool, cornerRadius: CGFloat = NativeKitMetrics.listRowCornerRadius) -> some View {
        modifier(NativeSelectionBackground(selected: selected, cornerRadius: cornerRadius))
    }
}

/// A section header in lists: caption semibold, secondary, 24 high, leading 16.
public struct NativeSectionHeader: View {
    public var title: String
    public init(_ title: String) { self.title = title }

    public var body: some View {
        Text(title)
            .font(NativeType.sectionHeader)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
            .frame(height: NativeKitMetrics.sectionHeaderHeight)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Matched characters of `title` in semibold (spec 3.5). `ranges` are character offsets.
public func highlightedTitle(_ title: String, matched offsets: [Int]) -> AttributedString {
    var text = AttributedString(title)
    guard !offsets.isEmpty else { return text }
    let set = Set(offsets)
    var index = text.startIndex
    var offset = 0
    while index < text.endIndex {
        let next = text.characters.index(after: index)
        if set.contains(offset) { text[index..<next].font = .body.weight(.semibold) }
        index = next
        offset += 1
    }
    return text
}
