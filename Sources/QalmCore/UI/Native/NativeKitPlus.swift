import AppKit
import SwiftUI

// Type and colour roles for the command bar, Windows, Control, Clipboard and Capture panels
// (design spec 2.1–2.3). Adds to `NativeUI.swift`; replaces nothing.

/// Deprecated bridge (UI-PRD 3.10): text styles by role, now Lumen type tokens. Deleted in P10.
public enum NativeType {
    /// The command bar's search field: Lumen `field`.
    public static var field: Font { QFont.standard(.field) }
    /// Answer card values and the colour card hex: Lumen `numeralL`.
    public static var hero: Font { QFont.standard(.numeralL) }
    /// Search fields of the Clipboard, Switcher and Picker panels: Lumen `rowTitle`.
    public static var panelField: Font { QFont.standard(.rowTitle) }
    public static var rowTitle: Font { QFont.standard(.rowTitle) }
    /// Lumen `label` (SF Pro Expanded 11 medium).
    public static var sectionHeader: Font { QFont.standard(.label) }
    /// Lumen `caption` with tabular digits.
    public static var meta: Font { QFont.standard(.caption).monospacedDigit() }
    public static var keyHint: Font { QFont.standard(.keycap) }
    public static var code: Font { QFont.standard(.code) }
}

/// Spacing and sizes shared by the five panels.
public enum NativeKitMetrics {
    /// Command bar glass radius (bridge: Lumen `frame`).
    public static var commandBarCornerRadius: CGFloat { QRadius.frame }
    /// Selected row and well radius inside lists (bridge: Lumen `control`).
    public static var listRowCornerRadius: CGFloat { QRadius.control }
    /// Inset of lists from the panel edge (concentric with the panel radius).
    public static let listInset: CGFloat = 6
    /// Bridge: Lumen `control`.
    public static var tileCornerRadius: CGFloat { QRadius.control }
    /// Action bar height (same as `PanelFooter`).
    public static let actionBarHeight: CGFloat = 36
    public static let sectionHeaderHeight: CGFloat = 24
    /// Smallest hit target.
    public static let minHitTarget: CGFloat = 28
}

/// The selection fill. Bridge: the Lumen `selection` tint with its solid `selectionEdge`; under
/// Increase Contrast the system selected-content colour with white text (unchanged).
public struct NativeSelectionBackground: ViewModifier {
    public var selected: Bool
    public var cornerRadius: CGFloat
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
                    if high {
                        shape.fill(Color(nsColor: .selectedContentBackgroundColor))
                    } else {
                        shape.fill(LumenBridge.color(.selection))
                            .overlay { shape.strokeBorder(LumenBridge.color(.selectionEdge), lineWidth: QStroke.hairline) }
                    }
                }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The fill colour for a selected row (offscreen renders, AppKit drawing).
    public static func fill(dark: Bool, increasedContrast: Bool) -> Color {
        increasedContrast ? Color(nsColor: .selectedContentBackgroundColor)
            : ResolvedTheme(theme: ThemeRegistry.active, scheme: dark ? .dark : .light).color(.selection)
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
