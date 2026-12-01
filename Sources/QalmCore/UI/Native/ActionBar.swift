import SwiftUI

/// Left side of the action bar: a toast, a row's status, a count.
public struct ActionBarStatus: Sendable, Equatable {
    public enum Style: Sendable, Equatable { case normal, success, failure }
    public var text: String
    public var symbol: String?
    public var style: Style

    public init(_ text: String, symbol: String? = nil, style: Style = .normal) {
        self.text = text
        self.symbol = symbol
        self.style = style
    }

    public static func failure(_ text: String) -> ActionBarStatus {
        ActionBarStatus(text, symbol: MetricState.warning.symbolName, style: .failure)
    }
}

/// The footer of the command bar, Windows picker, Control, Clipboard and Capture panels
/// (design spec 2.5): status on the left; on the right the primary action with ↩, extra
/// hints, and `Actions ⌘K`. 36 high under a divider; supersedes `PanelFooter` on these panels.
public struct ActionBar: View {
    public var status: ActionBarStatus?
    /// Primary action title; nil hides the `↩` hint.
    public var primary: String?
    /// Hints between the primary and `Actions ⌘K` ("Adjust ⇥", "Plain ⇧↩").
    public var hints: [KeyHint]
    /// False hides `Actions ⌘K`.
    public var showsActions: Bool
    /// Replaces the status text when set (the `⌃⌥ +` strip).
    public var leading: AnyView?

    public init(status: ActionBarStatus? = nil, primary: String? = nil, hints: [KeyHint] = [],
                showsActions: Bool = true, leading: AnyView? = nil) {
        self.status = status
        self.primary = primary
        self.hints = hints
        self.showsActions = showsActions
        self.leading = leading
    }

    public var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 14) {
                if let leading {
                    leading
                } else if let status {
                    HStack(spacing: 5) {
                        if let symbol = status.symbol {
                            Image(systemName: symbol)
                                .foregroundStyle(status.style == .failure ? Color.red
                                                 : status.style == .success ? Color.green : Color.secondary)
                                .accessibilityHidden(true)
                        }
                        Text(status.text)
                            .foregroundStyle(status.style == .failure ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .transition(.opacity)
                    .id(status.text)
                    .accessibilityElement(children: .combine)
                }
                Spacer(minLength: 8)
                if let primary { hint(primary, ["↩"], emphasized: true) }
                ForEach(hints) { hint($0.action, $0.keys, emphasized: false) }
                if showsActions { hint("Actions", ["⌘", "K"], emphasized: false) }
            }
            .font(NativeType.keyHint)
            .padding(.horizontal, 14)
            .frame(height: NativeKitMetrics.actionBarHeight - 1)
        }
        .frame(height: NativeKitMetrics.actionBarHeight)
    }

    private func hint(_ title: String, _ keys: [String], emphasized: Bool) -> some View {
        HStack(spacing: 5) {
            Text(title).foregroundStyle(emphasized ? .primary : .secondary)
            ShortcutText(keys)
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
