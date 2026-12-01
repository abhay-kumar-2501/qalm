import SwiftUI

/// Motion tokens for native panels (design spec 2.4). All one-shot; nothing repeats forever.
/// Reduce Motion turns every spring into a 0.12 s cross-fade (`resolved`).
public enum NativeMotion {
    /// Selection highlight sliding between rows.
    public static let select = Animation.spring(response: 0.22, dampingFraction: 0.86)
    /// Detail pane swaps, hero value changes, tiles.
    public static let settle = Animation.spring(response: 0.32, dampingFraction: 0.82)
    /// Row or tile press before a panel leaves.
    public static let press = Animation.spring(response: 0.26, dampingFraction: 0.68)
    /// Rows entering, toasts.
    public static let fade = Animation.easeOut(duration: 0.12)

    /// Panel in: alpha 0 → 1 over this many seconds; content scale from `panelInScale`.
    public static let panelInDuration: TimeInterval = 0.12
    public static let panelInScale: CGFloat = 0.985
    /// Panel out on Esc / click-away.
    public static let panelOutDuration: TimeInterval = 0.08
    /// Command bar height change (AppKit, top edge fixed).
    public static let resizeDuration: TimeInterval = 0.16
    /// The bar shrinks only after the row count has been stable this long.
    public static let shrinkDelay: Duration = .milliseconds(90)
    /// The detail pane opens after the selection has rested this long.
    public static let previewDwell: Duration = .milliseconds(120)
    /// Toast lifetime in the action bar.
    public static let toastDuration: Duration = .seconds(2)

    /// `animation`, or the Reduce Motion cross-fade.
    public static func resolved(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : animation
    }
}

public extension View {
    /// `withAnimation`-free helper: animates `value` changes with a token, honouring Reduce Motion.
    func nativeAnimation<V: Equatable>(_ token: Animation, value: V) -> some View {
        modifier(NativeAnimationModifier(token: token, value: value))
    }
}

private struct NativeAnimationModifier<V: Equatable>: ViewModifier {
    let token: Animation
    let value: V
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(NativeMotion.resolved(token, reduceMotion: reduceMotion), value: value)
    }
}
