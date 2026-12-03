import SwiftUI

/// Deprecated bridge (UI-PRD 3.10): motion tokens for native panels, now forwarding to Lumen
/// (`QMotion`). All one-shot; nothing repeats forever. Deleted in P10.
public enum NativeMotion {
    private static let m = QalmTheme.MotionTable.standard
    /// Selection highlight sliding between rows: Lumen `select`.
    public static var select: Animation { QMotion.resolved(.select, table: m) ?? QMotion.fade(m) }
    /// Detail pane swaps, hero value changes, tiles: Lumen `settle`.
    public static var settle: Animation { QMotion.resolved(.settle, table: m) ?? QMotion.fade(m) }
    /// Row or tile press before a panel leaves: Lumen `press`.
    public static var press: Animation { QMotion.resolved(.press, table: m) ?? QMotion.fade(m) }
    /// Rows entering, toasts: Lumen `fade`.
    public static var fade: Animation { QMotion.fade(m) }

    /// Panel in: Lumen `surfaceIn` duration and start scale.
    public static var panelInDuration: TimeInterval { m.surfaceIn }
    public static var panelInScale: CGFloat { CGFloat(m.surfaceInScale) }
    /// Panel out on Esc / click-away: Lumen `surfaceOut`.
    public static var panelOutDuration: TimeInterval { m.surfaceOut }
    /// Command bar height change (AppKit, top edge fixed): Lumen `resize`.
    public static var resizeDuration: TimeInterval { m.resize }
    /// The bar shrinks only after the row count has been stable this long.
    public static let shrinkDelay: Duration = .milliseconds(90)
    /// The detail pane opens after the selection has rested this long.
    public static let previewDwell: Duration = .milliseconds(120)
    /// Toast lifetime in the action bar.
    public static let toastDuration: Duration = .seconds(2)

    /// `animation`, or the Reduce Motion cross-fade.
    public static func resolved(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? QMotion.fade(m) : animation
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
