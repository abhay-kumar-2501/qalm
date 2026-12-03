import AppKit
import SwiftUI

// The native macOS look for every surface except the Island (which keeps the HUD tokens).
// System fonts and text styles, semantic colours, the user's accent colour, SF Symbols and the
// standard controls. Nothing here defines a palette: colours resolve through AppKit/SwiftUI so
// light, dark, Increase Contrast and the accent colour setting all follow the system.

/// Shared numbers for native surfaces. Standard values only; no custom palette.
/// (`NativeKitMetrics` is an alias of this enum.)
public enum NativeMetrics {
    /// Corner radius of floating panels and the command bar (Liquid Glass on macOS 26).
    public static let panelCornerRadius: CGFloat = 16
    /// Corner radius of cards and wells inside a panel.
    public static let cardCornerRadius: CGFloat = 10
    /// Corner radius of a selected row in a custom list.
    public static let rowCornerRadius: CGFloat = 6
    /// Padding inside a panel or card.
    public static let padding: CGFloat = 12
    /// Gap between cards.
    public static let spacing: CGFloat = 10

    // Command bar and lists (design spec 2.1–2.3).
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

// MARK: - Colours by role

public extension MetricState {
    /// The system semantic colour for a state: green, orange, red.
    var color: Color {
        switch self {
        case .normal: .green
        case .caution: .orange
        case .warning: .red
        }
    }

    /// AppKit twin of `color`.
    var nsColor: NSColor {
        switch self {
        case .normal: .systemGreen
        case .caution: .systemOrange
        case .warning: .systemRed
        }
    }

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
    /// The system colour for this role on native surfaces: primary text, the user's accent colour,
    /// or the semantic orange, secondary, green and red.
    var systemColor: Color {
        switch self {
        case .primary: .primary
        case .accent: .accentColor
        case .caution: .orange
        case .muted: .secondary
        case .normal: .green
        case .warning: .red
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
            .foregroundStyle(neutral ? AnyShapeStyle(.secondary) : AnyShapeStyle(tint.systemColor))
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

/// The standard close control for a panel header: a small secondary ✕ that highlights on
/// hover, with a 28 pt hit target. Esc and ⌘W do the same. Without an `action` it closes the
/// window it is in the way the user closes it (`performClose`, which fades a `FloatingPanel` out
/// and hands focus back).
public struct PanelCloseButton: View {
    private let action: (() -> Void)?
    @State private var hovering = false
    @State private var host = HostWindow()

    public init(action: (() -> Void)? = nil) {
        self.action = action
    }

    public var body: some View {
        Button {
            if let action { action() } else { host.window?.performClose(nil) }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(hovering ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: 22, height: 22)
                .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(Color.clear), in: Circle())
                .frame(width: NativeMetrics.minHitTarget, height: NativeMetrics.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .background(HostWindowReader(host: host))
        .help("Close (Esc)")
        .accessibilityLabel("Close")
    }
}

/// The window a SwiftUI view is in (weak), for controls that act on their own window.
@MainActor final class HostWindow {
    weak var window: NSWindow?
}

private struct HostWindowReader: NSViewRepresentable {
    let host: HostWindow

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.host = host
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.host = host
        host.window = view.window
    }

    final class ReaderView: NSView {
        var host: HostWindow?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            host?.window = window
        }
    }
}

/// The root of a floating panel: an optional header (title in `.headline`, a status badge,
/// trailing captions, and a close button when `onClose` is set), the content and an optional
/// footer. The window draws the glass.
public struct NativePanel<Content: View>: View {
    public var title: String?
    public var badge: PanelBadge?
    public var captions: [String]
    public var footer: PanelFooter?
    /// Shows a ✕ at the trailing end of the header that calls this.
    public var onClose: (() -> Void)?
    private let content: Content

    public init(title: String? = nil, badge: PanelBadge? = nil, captions: [String] = [],
                footer: PanelFooter? = nil, onClose: (() -> Void)? = nil,
                @ViewBuilder content: () -> Content) {
        self.title = title
        self.badge = badge
        self.captions = captions
        self.footer = footer
        self.onClose = onClose
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) {
            if title != nil || onClose != nil {
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        if let title {
                            Text(title)
                                .font(.headline)
                                .lineLimit(1)
                        }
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
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    if let onClose { PanelCloseButton(action: onClose) }
                }
                .padding(.horizontal, NativeMetrics.padding + 4)
                .padding(.top, NativeMetrics.padding)
                .padding(.bottom, 8)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let footer { footer }
        }
    }
}

// MARK: - Surfaces

public extension View {
    /// A card or well inside a panel: the system quaternary fill at the card radius.
    func nativeCard(padding: CGFloat = NativeMetrics.padding) -> some View {
        self.padding(padding)
            .background(.quaternary.opacity(0.6),
                        in: RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
    }

    /// Row treatment for custom lists in panels: padding, and the shared selection fill
    /// (`nativeSelection`), so every list in qalm selects the same way.
    func nativeRow(selected: Bool) -> some View {
        self.padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .nativeSelection(selected)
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
