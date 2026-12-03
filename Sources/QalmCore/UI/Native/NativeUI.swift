import AppKit
import SwiftUI

// The native macOS look for every surface except the Island (which keeps the HUD tokens).
// System fonts and text styles, semantic colours, the user's accent colour, SF Symbols and the
// standard controls. Nothing here defines a palette: colours resolve through AppKit/SwiftUI so
// light, dark, Increase Contrast and the accent colour setting all follow the system.

/// Deprecated bridge (UI-PRD 3.10): shared numbers for native surfaces, now forwarding to Lumen
/// (`QRadius`, `QSpace`). Deleted in P10.
public enum NativeMetrics {
    /// Corner radius of floating panels: Lumen `frame`.
    public static var panelCornerRadius: CGFloat { QRadius.frame }
    /// Corner radius of cards and wells inside a panel: Lumen `plate`.
    public static var cardCornerRadius: CGFloat { QRadius.plate }
    /// Corner radius of a selected row in a custom list: Lumen `control`.
    public static var rowCornerRadius: CGFloat { QRadius.control }
    /// Padding inside a panel or card: Lumen body padding.
    public static var padding: CGFloat { QSpace.bodyPadding }
    /// Gap between cards: Lumen plate gap.
    public static var spacing: CGFloat { QSpace.plateGap }
}

// MARK: - Colours by role

public extension MetricState {
    /// The state colour (bridge: the active Lumen theme's `normal`, `caution`, `warning`,
    /// following the appearance it is drawn in).
    var color: Color { Color(nsColor: LumenBridge.stateNSColor(self)) }

    /// AppKit twin of `color`.
    var nsColor: NSColor { LumenBridge.stateNSColor(self) }

    /// The SF Symbol that carries the state without colour.
    var symbolName: String {
        switch self {
        case .normal: "checkmark.circle.fill"
        case .caution: "exclamationmark.triangle.fill"
        case .warning: "xmark.octagon.fill"
        }
    }

    /// Sentence-case word for the state: "Normal", "Caution", "Warning".
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public extension HUDTint {
    /// The colour for this role on native surfaces (glyphs, tag fills). Primary and muted stay
    /// the system vibrant styles (they may sit on clear glass, UI-PRD 3.2.3); accent is the
    /// graphics accent (the user's accent in the `system` theme); states forward to Lumen.
    var systemColor: Color {
        switch self {
        case .primary: .primary
        case .accent: LumenBridge.color(.accentGraphic)
        case .caution: LumenBridge.color(.caution)
        case .muted: .secondary
        case .normal: LumenBridge.color(.normal)
        case .warning: LumenBridge.color(.warning)
        }
    }
}

// MARK: - Status and tags

/// A state shown as an SF Symbol in its semantic colour beside sentence-case text.
/// `StatusBadge("Charging", state: .normal)`. VoiceOver reads the text and the state.
public struct StatusBadge: View {
    public var text: String
    public var state: MetricState

    public init(_ text: String, state: MetricState) {
        self.text = text
        self.state = state
    }

    /// What VoiceOver reads.
    public var spokenText: String { state == .normal ? text : "\(text), \(state.title)" }

    public var body: some View {
        HStack(spacing: 4) {
            Image(systemName: state.symbolName)
                .foregroundStyle(state.color)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(.secondary)
        }
        .font(.caption)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenText)
    }
}

/// A small tag: caption text in a capsule. Neutral by default; a tint colours text and fill.
/// The text is drawn as written (sentence case).
public struct TagLabel: View {
    public var text: String
    public var tint: HUDTint

    public init(_ text: String, tint: HUDTint = .primary) {
        self.text = text
        self.tint = tint
    }

    public var body: some View {
        let neutral = tint == .primary || tint == .muted
        Text(text)
            .font(.caption)
            // Text keeps the text-safe accent; the fill carries the graphics accent.
            .foregroundStyle(neutral ? AnyShapeStyle(.secondary)
                             : tint == .accent ? AnyShapeStyle(LumenBridge.color(.accent)) : AnyShapeStyle(tint.systemColor))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(neutral ? AnyShapeStyle(.quaternary) : AnyShapeStyle(tint.systemColor.opacity(0.15)),
                        in: Capsule())
            .fixedSize()
    }
}

/// A keyboard shortcut as macOS menus draw it: the glyphs run together in secondary text,
/// `⌃⌥Space`. VoiceOver reads the key names.
public struct ShortcutText: View {
    public var keys: [String]

    public init(_ keys: [String]) { self.keys = keys }
    public init(_ key: String) { self.keys = [key] }

    public var body: some View {
        Text(keys.joined())
            .foregroundStyle(.secondary)
            .fixedSize()
            .accessibilityLabel(keys.map(Self.spoken).joined(separator: " "))
    }

    /// Spoken form of the common modifier and key glyphs.
    public static func spoken(_ key: String) -> String {
        switch key {
        case "⌃": "Control"
        case "⌥": "Option"
        case "⌘": "Command"
        case "⇧": "Shift"
        case "⎋": "Escape"
        case "↩", "⏎": "Return"
        case "⇥": "Tab"
        case "⌫": "Delete"
        case "←": "Left arrow"
        case "→": "Right arrow"
        case "↑": "Up arrow"
        case "↓": "Down arrow"
        default: key
        }
    }
}

/// One key hint for a panel footer: `⌃⌘ Space` with its action `Open`.
public struct KeyHint: Identifiable, Sendable, Equatable {
    public var keys: [String]
    public var action: String
    public var id: String { keys.joined() + "/" + action }

    public init(keys: [String], action: String) {
        self.keys = keys
        self.action = action
    }
}

// MARK: - Panel structure

/// The badge in a panel header: `System normal`.
public struct PanelBadge: Sendable, Equatable {
    public var text: String
    public var state: MetricState

    public init(_ text: String, state: MetricState = .normal) {
        self.text = text
        self.state = state
    }

    /// `System normal`, `System caution`, `System warning`.
    public static func system(_ state: MetricState) -> PanelBadge {
        PanelBadge("System \(state.rawValue)", state: state)
    }
}

/// A panel footer: context on the left and key hints on the right, in caption secondary text
/// under a standard divider.
public struct PanelFooter: View {
    public var context: String
    public var keyHints: [KeyHint]

    public init(context: String, keyHints: [KeyHint] = []) {
        self.context = context
        self.keyHints = keyHints
    }

    public var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                Text(context)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                ForEach(keyHints) { hint in
                    HStack(spacing: 4) {
                        ShortcutText(hint.keys)
                        Text(hint.action)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, NativeMetrics.padding)
            .padding(.vertical, 6)
        }
    }
}

/// The root of a floating panel: an optional header (title in `.headline`, a status badge,
/// trailing captions), the content and an optional footer. The window draws the glass.
public struct NativePanel<Content: View>: View {
    public var title: String?
    public var badge: PanelBadge?
    public var captions: [String]
    public var footer: PanelFooter?
    private let content: Content

    public init(title: String? = nil, badge: PanelBadge? = nil, captions: [String] = [],
                footer: PanelFooter? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.badge = badge
        self.captions = captions
        self.footer = footer
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) {
            if let title {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                    if let badge { StatusBadge(badge.text, state: badge.state) }
                    Spacer(minLength: 8)
                    ForEach(Array(captions.enumerated()), id: \.offset) { _, caption in
                        Text(caption)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, NativeMetrics.padding + 4)
                .padding(.top, NativeMetrics.padding)
                .padding(.bottom, 8)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let footer { footer }
        }
    }
}

// MARK: - Surfaces

public extension View {
    /// A card or well inside a panel. Bridge: the Lumen `plate` at the plate radius.
    func nativeCard(padding: CGFloat = NativeMetrics.padding) -> some View {
        self.padding(padding)
            .background(LumenBridge.color(.plate),
                        in: RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
    }

    /// Row treatment for custom lists in panels: padding, and (bridge) the Lumen `selection`
    /// tint with its solid `selectionEdge` at the row radius.
    func nativeRow(selected: Bool) -> some View {
        self.padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? AnyShapeStyle(LumenBridge.color(.selection)) : AnyShapeStyle(Color.clear),
                        in: RoundedRectangle(cornerRadius: NativeMetrics.rowCornerRadius, style: .continuous))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: NativeMetrics.rowCornerRadius, style: .continuous)
                        .strokeBorder(LumenBridge.color(.selectionEdge), lineWidth: QStroke.hairline)
                }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Liquid Glass on macOS 26 at the given radius; the regular material before.
    @ViewBuilder func nativeGlass(cornerRadius: CGFloat = NativeMetrics.panelCornerRadius) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}
