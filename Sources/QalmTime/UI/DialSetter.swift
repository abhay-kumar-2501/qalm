import AppKit
import SwiftUI

/// Arithmetic of the dial setter: one turn is 60 minutes, lengths snap to 1 minute up to an
/// hour and to 5 minutes above, and dragging past 12 keeps counting (61, 62 …) instead of
/// jumping back to 0.
enum DialSetterMath {
    static let maxMinutes = 240
    static let turn = 2 * Double.pi

    /// The new unwrapped angle when the pointer moves to `angle` (0..<2π) from an unwrapped
    /// `total`: the shortest way round from where `total` points, never below zero.
    static func unwrap(total: Double, toAngle angle: Double) -> Double {
        let current = SweepMath.normalized(total)
        var delta = SweepMath.normalized(angle) - current
        if delta > .pi { delta -= turn }
        if delta < -.pi { delta += turn }
        return min(max(0, total + delta), turnsFor(minutes: maxMinutes))
    }

    /// Snapped whole minutes for an unwrapped angle.
    static func minutes(forTotalAngle total: Double) -> Int {
        let raw = max(0, total) / turn * 60
        let snapped: Int
        if raw <= 60 {
            snapped = Int(raw.rounded())
        } else {
            snapped = 60 + Int(((raw - 60) / 5).rounded()) * 5
        }
        return min(max(0, snapped), maxMinutes)
    }

    static func turnsFor(minutes: Int) -> Double { Double(minutes) / 60 * turn }

    /// Arrow keys: ±1 (or ±5 with Shift), clamped to 0…240.
    static func stepped(_ minutes: Int, by delta: Int) -> Int {
        min(max(0, minutes + delta), maxMinutes)
    }

    /// The arc shown for a pending length: the part of the current turn (a full circle at
    /// whole hours).
    static func arcFraction(minutes: Int) -> Double {
        guard minutes > 0 else { return 0 }
        let rest = minutes % 60
        return rest == 0 ? 1 : Double(rest) / 60
    }
}

/// Makes the dial a setter when no timer exists: drag round the bezel, arrow keys, Return to
/// start. One adjustable accessibility element, "Timer length".
struct DialSetterGesture: ViewModifier {
    let model: TimePanelModel
    let side: CGFloat
    @State private var total: Double?

    func body(content: Content) -> some View {
        content
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let geometry = DialGeometry(side: side)
                let start = total ?? DialSetterMath.turnsFor(minutes: model.setterMinutes)
                let next = DialSetterMath.unwrap(total: start, toAngle: geometry.angle(of: value.location))
                total = next
                setMinutes(DialSetterMath.minutes(forTotalAngle: next))
            }.onEnded { _ in total = nil })
            .focusable()
            .focusEffectDisabled(false)
            .onKeyPress(keys: [.upArrow, .rightArrow, .downArrow, .leftArrow]) { press in
                let step = press.modifiers.contains(.shift) ? 5 : 1
                let up = press.key == .upArrow || press.key == .rightArrow
                setMinutes(DialSetterMath.stepped(model.setterMinutes, by: up ? step : -step))
                return .handled
            }
            .onKeyPress(.return) {
                model.startSetter()
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Timer length")
            .accessibilityValue(model.setterMinutes == 0 ? "None" : TimeText.spoken(Double(model.setterMinutes) * 60))
            .accessibilityHint("Adjust, then press Return to start")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: setMinutes(DialSetterMath.stepped(model.setterMinutes, by: 1))
                case .decrement: setMinutes(DialSetterMath.stepped(model.setterMinutes, by: -1))
                @unknown default: break
                }
            }
    }

    private func setMinutes(_ minutes: Int) {
        guard minutes != model.setterMinutes else { return }
        model.setterMinutes = minutes
        // One detent per snapped minute; the hand is on the trackpad (BRAND 10.6).
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }
}
