import AppKit
import QuartzCore
import SwiftUI

/// How a `SweepLayerView` draws. Radii are fractions of the dial radius R; widths are points.
struct SweepStyle: Equatable {
    var arcRadius: CGFloat = DialGeometry.arcRadius
    /// nil: 0.045R, the spec's dial arc.
    var arcWidth: CGFloat?
    var arcColor: Color = .accentColor
    var arcOpacity: Double = 1
    /// nil: no track under the arc.
    var trackColor: Color? = Color(nsColor: .quaternaryLabelColor)
    var handColor: Color = .accentColor
    var handWidth: CGFloat = 2
    var secondaryColor: Color = .indigo
    var secondaryWidth: CGFloat = 1.5
    var handTail: CGFloat = DialGeometry.handTail
    var handLength: CGFloat = DialGeometry.handLength
    var showsCap = true
}

/// A progress arc and up to two hands on `CALayer`s, moved by `CABasicAnimation`s that the
/// render server runs: no app timer, near-zero app CPU (design spec 0.4).
///
/// Animations exist only while the environment's `windowActivity` is true; otherwise, and
/// whenever the state changes, every animation is removed and a fixed pose is set from the
/// absolute dates, so nothing drifts. Under Reduce Motion the hands are hidden and arcs still
/// drain; in Low Power Mode hands step once per second.
struct SweepLayerView: NSViewRepresentable {
    var state: SweepState
    var style = SweepStyle()

    func makeNSView(context: Context) -> SweepLayerHostView {
        SweepLayerHostView()
    }

    func updateNSView(_ view: SweepLayerHostView, context: Context) {
        let environment = context.environment
        view.update(state: state,
                    colors: SweepColors(style: style, environment: environment),
                    style: style,
                    active: environment.windowActivity,
                    reduceMotion: environment.accessibilityReduceMotion,
                    lowPower: environment.lowPowerMode,
                    increasedContrast: environment.colorSchemeContrast == .increased)
    }

    static func dismantleNSView(_ view: SweepLayerHostView, coordinator: ()) {
        view.removeAnimations()
    }
}

/// Colours resolved for the current appearance (CALayers take CGColors).
struct SweepColors: Equatable {
    var arc: CGColor
    var track: CGColor?
    var hand: CGColor
    var secondary: CGColor

    init(arc: CGColor, track: CGColor?, hand: CGColor, secondary: CGColor) {
        self.arc = arc
        self.track = track
        self.hand = hand
        self.secondary = secondary
    }

    init(style: SweepStyle, environment: EnvironmentValues) {
        arc = style.arcColor.resolve(in: environment).cgColor
        track = style.trackColor?.resolve(in: environment).cgColor
        hand = style.handColor.resolve(in: environment).cgColor
        secondary = style.secondaryColor.resolve(in: environment).cgColor
    }

    static let fallback = SweepColors(arc: NSColor.controlAccentColor.cgColor, track: NSColor.quaternaryLabelColor.cgColor,
                                      hand: NSColor.controlAccentColor.cgColor, secondary: NSColor.systemIndigo.cgColor)
}

/// The AppKit side of `SweepLayerView`. Public to the target for tests, which drive `update`
/// directly and read `animationKeys()` on the layers.
@MainActor final class SweepLayerHostView: NSView {
    let trackLayer = CAShapeLayer()
    let arcLayer = CAShapeLayer()
    let primaryHand = CAShapeLayer()
    let secondaryHand = CAShapeLayer()
    let capLayer = CAShapeLayer()

    /// Injectable for tests.
    var clock: () -> Date = { Date() }

    private struct Inputs: Equatable {
        var state: SweepState
        var active: Bool
        var reduceMotion: Bool
        var lowPower: Bool
    }

    private var inputs: Inputs?
    private var style = SweepStyle()
    private var colors = SweepColors.fallback
    private var increasedContrast = false
    private lazy var delegateProxy = SweepAnimationDelegate(owner: self)

    static let handKey = "qalm.hand"
    static let secondaryKey = "qalm.secondaryHand"
    static let arcKey = "qalm.arc"

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = false
        for shape in [trackLayer, arcLayer] {
            shape.fillColor = nil
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
        for hand in [secondaryHand, primaryHand] {
            hand.shadowOpacity = 0.18
            hand.shadowOffset = CGSize(width: 0, height: -1)
            hand.shadowRadius = 1
            layer?.addSublayer(hand)
        }
        layer?.addSublayer(capLayer)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The layers that may carry animations.
    var animatedLayers: [CALayer] { [arcLayer, primaryHand, secondaryHand] }

    /// True when any layer has an animation attached.
    var hasAnimations: Bool { animatedLayers.contains { !($0.animationKeys() ?? []).isEmpty } }

    // MARK: Update

    func update(state: SweepState, colors: SweepColors = .fallback, style: SweepStyle = SweepStyle(),
                active: Bool, reduceMotion: Bool = false, lowPower: Bool = false, increasedContrast: Bool = false) {
        let geometryChanged = style != self.style || colors != self.colors || increasedContrast != self.increasedContrast
        self.style = style
        self.colors = colors
        self.increasedContrast = increasedContrast
        if geometryChanged { layoutShapes() }
        let next = Inputs(state: state, active: active, reduceMotion: reduceMotion, lowPower: lowPower)
        guard next != inputs else { return }
        inputs = next
        apply()
    }

    override func layout() {
        super.layout()
        layoutShapes()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutShapes()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { removeAnimations() } else if inputs != nil { apply() }
    }

    func removeAnimations() {
        for layer in animatedLayers { layer.removeAllAnimations() }
    }

    /// Removes every animation, sets the pose for now, then adds animations if active.
    func apply() {
        guard let inputs else { return }
        removeAnimations()
        let now = clock()
        let state = inputs.state
        let showHands = !inputs.reduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let fraction = state.arc.fraction(at: now)
        arcLayer.isHidden = fraction == nil
        trackLayer.isHidden = fraction == nil || colors.track == nil
        arcLayer.strokeEnd = CGFloat(fraction ?? 0)
        pose(primaryHand, state.hand, now: now, visible: showHands, stepped: inputs.lowPower)
        pose(secondaryHand, state.secondaryHand, now: now, visible: showHands, stepped: inputs.lowPower)
        capLayer.isHidden = !showHands || !style.showsCap || (state.hand.isHidden && state.secondaryHand.isHidden)
        CATransaction.commit()

        guard inputs.active, state.isMoving else { return }
        let layerNow = arcLayer.convertTime(CACurrentMediaTime(), from: nil)
        addArcAnimation(state.arc, now: now, layerNow: layerNow)
        if showHands {
            addHandAnimation(primaryHand, state.hand, key: Self.handKey, now: now, lowPower: inputs.lowPower)
            addHandAnimation(secondaryHand, state.secondaryHand, key: Self.secondaryKey, now: now, lowPower: inputs.lowPower)
        }
    }

    private func pose(_ layer: CAShapeLayer, _ hand: SweepState.Hand, now: Date, visible: Bool, stepped: Bool) {
        guard visible, let angle = hand.angle(at: now, stepped: stepped) else {
            layer.isHidden = true
            return
        }
        layer.isHidden = false
        layer.setAffineTransform(CGAffineTransform(rotationAngle: -CGFloat(angle)))
    }

    private func addArcAnimation(_ arc: SweepState.Arc, now: Date, layerNow: CFTimeInterval) {
        switch arc {
        case .none, .fixed:
            return
        case .draining(let until, _):
            let remaining = until.timeIntervalSince(now)
            guard remaining > 0, let from = arc.fraction(at: now) else { return }
            let animation = CABasicAnimation(keyPath: "strokeEnd")
            animation.fromValue = from
            animation.toValue = 0
            animation.duration = remaining
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
            arcLayer.add(animation, forKey: Self.arcKey)
        case .filling(let since, let period):
            guard period > 0 else { return }
            let phase = SweepMath.unit(now.timeIntervalSince(since) / period) * period
            let animation = CABasicAnimation(keyPath: "strokeEnd")
            animation.fromValue = 0
            animation.toValue = 1
            animation.duration = period
            animation.repeatCount = 60
            animation.beginTime = layerNow - phase
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            animation.isRemovedOnCompletion = false
            arcLayer.add(animation, forKey: Self.arcKey)
        }
    }

    private func addHandAnimation(_ layer: CAShapeLayer, _ hand: SweepState.Hand, key: String, now: Date, lowPower: Bool) {
        guard case .sweeping(let anchor, let period) = hand, period > 0 else { return }
        let layerNow = layer.convertTime(CACurrentMediaTime(), from: nil)
        // Seconds into the current turn; the animation starts that long ago so its turns line
        // up with the anchor, and a countdown's last turn ends at 12 exactly at the anchor.
        let phase = SweepMath.unit(now.timeIntervalSince(anchor) / period) * period
        let remaining = hand.remaining(at: now)
        let animation: CAPropertyAnimation
        if lowPower {
            let steps = max(1, Int(period.rounded()))
            let frames = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            frames.values = (0..<steps).map { -2 * Double.pi * Double($0) / Double(steps) }
            frames.keyTimes = (0..<steps).map { NSNumber(value: Double($0) / Double(steps)) }
            frames.calculationMode = .discrete
            animation = frames
        } else {
            let sweep = CABasicAnimation(keyPath: "transform.rotation.z")
            sweep.fromValue = 0
            sweep.toValue = -2 * Double.pi
            sweep.timingFunction = CAMediaTimingFunction(name: .linear)
            animation = sweep
        }
        animation.duration = period
        animation.beginTime = layerNow - phase
        if let remaining {
            animation.repeatCount = Float((phase + remaining) / period)
            animation.fillMode = .forwards
        } else {
            // Open-ended: an hour of turns, re-added by the delegate while still sweeping.
            animation.repeatCount = 60
            animation.delegate = delegateProxy
        }
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: key)
    }

    fileprivate func animationEnded(finished: Bool) {
        guard finished, let inputs, inputs.active else { return }
        let openEnded = [inputs.state.hand, inputs.state.secondaryHand].contains { hand in
            if case .sweeping = hand { return hand.remaining(at: clock()) == nil }
            return false
        }
        if openEnded { apply() }
    }

    // MARK: Shapes

    private func layoutShapes() {
        let size = bounds.size
        let r = min(size.width, size.height) / 2
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let lineScale: CGFloat = increasedContrast ? 1.5 : 1
        let arcWidth = (style.arcWidth ?? DialGeometry.arcWidth * r) * lineScale
        let arcRadius = style.arcRadius * r
        let circle = CGMutablePath()
        circle.addArc(center: center, radius: max(arcRadius, 0.1), startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for shape in [trackLayer, arcLayer] {
            shape.frame = bounds
            shape.path = circle
            shape.lineWidth = arcWidth
        }
        trackLayer.strokeColor = colors.track
        arcLayer.strokeColor = colors.arc
        arcLayer.opacity = Float(style.arcOpacity)

        for (hand, width, color) in [(primaryHand, style.handWidth, colors.hand), (secondaryHand, style.secondaryWidth, colors.secondary)] {
            let transform = hand.affineTransform()
            hand.setAffineTransform(.identity)
            hand.bounds = CGRect(origin: .zero, size: size)
            hand.position = center
            hand.path = Self.needle(center: CGPoint(x: size.width / 2, y: size.height / 2), radius: r,
                                    tail: style.handTail, length: style.handLength, width: width)
            hand.fillColor = color
            hand.shadowColor = NSColor.black.cgColor
            hand.setAffineTransform(transform)
        }
        let cap = DialGeometry.capRadius * r
        capLayer.frame = bounds
        capLayer.path = CGPath(ellipseIn: CGRect(x: center.x - cap, y: center.y - cap, width: cap * 2, height: cap * 2), transform: nil)
        capLayer.fillColor = colors.hand
        CATransaction.commit()
    }

    /// A tapered needle pointing up (y-up) from `tail`·R below the centre to `length`·R above.
    static func needle(center: CGPoint, radius r: CGFloat, tail: CGFloat, length: CGFloat, width: CGFloat) -> CGPath {
        let base = width * 0.75
        let tip = max(width * 0.3, 0.5)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: center.x - base, y: center.y - tail * r))
        path.addLine(to: CGPoint(x: center.x - tip, y: center.y + length * r))
        path.addLine(to: CGPoint(x: center.x + tip, y: center.y + length * r))
        path.addLine(to: CGPoint(x: center.x + base, y: center.y - tail * r))
        path.closeSubpath()
        return path
    }
}

/// Weak bridge for `CAAnimationDelegate` (an animation retains its delegate).
@MainActor private final class SweepAnimationDelegate: NSObject, @preconcurrency CAAnimationDelegate {
    weak var owner: SweepLayerHostView?

    init(owner: SweepLayerHostView) {
        self.owner = owner
    }

    func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        owner?.animationEnded(finished: flag)
    }
}
