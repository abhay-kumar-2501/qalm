import SwiftUI

/// Lumen motion (UI-PRD 3.7). Every token is one-shot and value-triggered; nothing repeats.
/// `QMotion.resolved(_:...)` is the one resolver: under Reduce Motion every token becomes `fade`;
/// under Low Power Mode `level` and `stagger` are skipped (nil).
public enum QMotion {
    public enum Token: String, CaseIterable, Sendable {
        case glide, select, settle, press, morphOpen, morphClose, value, level
        case surfaceIn, surfaceOut, resize, spark, sweep, stagger, fade
    }

    /// The animation for `token`, or nil when it must not animate at all.
    public static func resolved(_ token: Token, table m: QalmTheme.MotionTable = .standard,
                                rendering: QRendering = .standard) -> Animation? {
        if rendering.lowPower, token == .level || token == .stagger { return nil }
        if rendering.reduceMotion { return fade(m) }
        switch token {
        case .glide: return spring(m.glide)
        case .select: return spring(m.select)
        case .settle: return spring(m.settle)
        case .press: return spring(m.press)
        case .morphOpen: return spring(m.morphOpen)
        case .morphClose: return spring(m.morphClose)
        case .value: return .snappy(duration: m.value)
        case .level: return .easeInOut(duration: m.level)
        case .surfaceIn: return .easeOut(duration: m.surfaceIn)
        case .surfaceOut: return .easeIn(duration: m.surfaceOut)
        case .resize: return .easeInOut(duration: m.resize)
        case .spark: return .easeOut(duration: m.spark)
        case .sweep: return .linear(duration: m.sweep)
        case .stagger: return .easeOut(duration: m.surfaceIn)
        case .fade: return fade(m)
        }
    }

    /// The Reduce Motion substitute for every token.
    public static func fade(_ m: QalmTheme.MotionTable = .standard) -> Animation { .easeOut(duration: m.fade) }

    static func spring(_ s: QalmTheme.Spring) -> Animation { .spring(response: s.response, dampingFraction: s.damping) }

    // MARK: Decorative motion, each off under Reduce Motion

    /// Whether values roll (`.contentTransition(.numericText(value:))`).
    public static func allowsNumericRoll(_ r: QRendering) -> Bool { !r.reduceMotion }
    /// Whether the confirmation spark plays.
    public static func allowsSpark(_ r: QRendering) -> Bool { !r.reduceMotion }
    /// Whether gauges and levels animate (otherwise they jump).
    public static func allowsLevelMotion(_ r: QRendering) -> Bool { !r.reduceMotion && !r.lowPower }
    /// Press feedback scale (1 under Reduce Motion).
    public static func pressScale(_ r: QRendering, table m: QalmTheme.MotionTable = .standard) -> CGFloat {
        r.reduceMotion ? 1 : CGFloat(m.pressScale)
    }
    /// The scale a surface starts from on `surfaceIn` (1 under Reduce Motion).
    public static func surfaceInScale(_ r: QRendering, table m: QalmTheme.MotionTable = .standard) -> CGFloat {
        r.reduceMotion ? 1 : CGFloat(m.surfaceInScale)
    }
    /// Delay before item `index` appears in a stagger: 20 ms per item, capped at 0.12 s; 0 under
    /// Reduce Motion or Low Power. Only the Telemetry overview's tiles use it.
    public static func staggerDelay(_ index: Int, _ r: QRendering, table m: QalmTheme.MotionTable = .standard) -> Double {
        guard !r.reduceMotion, !r.lowPower, index > 0 else { return 0 }
        return min(Double(index) * m.staggerStep, m.staggerCap)
    }

    // MARK: Durations for AppKit (frame animations)

    public static func surfaceInDuration(_ m: QalmTheme.MotionTable = .standard) -> TimeInterval { m.surfaceIn }
    public static func surfaceOutDuration(_ m: QalmTheme.MotionTable = .standard) -> TimeInterval { m.surfaceOut }
    public static func resizeDuration(_ m: QalmTheme.MotionTable = .standard) -> TimeInterval { m.resize }
}

public extension View {
    /// Animates `value` changes with a Lumen motion token from `\.qTheme`, honouring Reduce
    /// Motion, Low Power Mode and `\.qSurfaceVisible` (no animation while hidden).
    func qAnimation<V: Equatable>(_ token: QMotion.Token, value: V) -> some View {
        modifier(QAnimationModifier(token: token, value: value))
    }
}

private struct QAnimationModifier<V: Equatable>: ViewModifier {
    let token: QMotion.Token
    let value: V
    @Environment(\.qTheme) private var theme
    @Environment(\.qSurfaceVisible) private var visible

    func body(content: Content) -> some View {
        content.animation(visible ? theme.animation(token) : nil, value: value)
    }
}
