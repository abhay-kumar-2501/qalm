import AppKit
import QalmCore
import QuartzCore

/// The Island's shape as Core Animation layers: the black fill, and the mask the content is
/// revealed through (the same outline, less the hardware cutout). Both play the same keyframes
/// (same begin, key times and duration), so the fill and the content's edge are frame-locked. The
/// render server plays them at up to 120 Hz; the main thread does nothing per frame.
@MainActor final class IslandMorphLayers {
    /// Holds `fill`; add it to the shape view's layer.
    let fillRoot = CALayer()
    let fill = CAShapeLayer()
    /// Holds `mask`; the content container's `layer.mask`.
    let maskRoot = CALayer()
    let mask = CAShapeLayer()

    nonisolated static let morphKey = "morph"
    nonisolated static let fadeKey = "fade"
    /// Core Animation files every `CATransition` under this key, whatever key it was added with.
    nonisolated static let transitionKey = "transition"
    /// The frame rate the morph asks for: 120 Hz on ProMotion, never under 80. The fades ask the
    /// same, so nothing in one shape change runs at a lower rate than the rest.
    static let frameRate = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)

    /// What is on screen now: the presentation layer's opacity and path (nil: nothing rendered
    /// yet, the model is what shows). A seam, so tests can give a mid-animation value.
    var presentedOpacity: @MainActor (CALayer) -> Float? = { $0.presentation()?.opacity }
    var presentedPath: @MainActor (CAShapeLayer) -> CGPath? = { $0.presentation()?.path }

    init() {
        let still: [String: any CAAction] = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(),
                                             "sublayerTransform": NSNull(), "opacity": NSNull(), "contents": NSNull()]
        for layer in [fillRoot, fill, maskRoot, mask] {
            layer.actions = still
            layer.anchorPoint = .zero
        }
        fill.fillColor = NSColor.black.cgColor
        mask.fillColor = NSColor.black.cgColor
        mask.fillRule = .evenOdd
        fillRoot.addSublayer(fill)
        maskRoot.addSublayer(mask)
    }

    /// Draws at the display's pixel density (`backingScaleFactor`); set again when the Island
    /// moves to another display or its scale changes.
    func setScale(_ scale: CGFloat) {
        let scale = scale > 0 ? scale : 1
        for layer in [fillRoot, fill, maskRoot, mask] where layer.contentsScale != scale { layer.contentsScale = scale }
    }

    /// Lays the shapes out for a panel at `frame` whose shapes are drawn from `anchor` (both global):
    /// the outline's origin at the anchor, y down. Changing it never moves the shape on screen.
    func layout(frame: CGRect, anchor: CGPoint) {
        let flip = CGAffineTransform(translationX: anchor.x - frame.minX, y: anchor.y - frame.minY).scaledBy(x: 1, y: -1)
        for root in [fillRoot, maskRoot] {
            root.frame = CGRect(origin: .zero, size: frame.size)
            root.sublayerTransform = CATransform3DMakeAffineTransform(flip)
        }
    }

    /// Shows `state`; with `timeline`, plays it (its target must be `state`). `keyframes`: the
    /// timeline's, when the caller already has them (computed once per morph).
    func show(_ state: IslandMorphState, concave: Bool, hole: IslandMorphState?, timeline: IslandMorphTimeline? = nil,
              keyframes: [IslandMorphState]? = nil) {
        for layer in [fill, mask] {
            layer.removeAnimation(forKey: Self.morphKey)
            layer.removeAnimation(forKey: Self.transitionKey)
        }
        fill.path = IslandOutline.path(state, concave: concave)
        mask.path = IslandOutline.mask(state, concave: concave, hole: hole)
        guard let timeline, timeline.frameCount > 0 else { return }
        let frames = keyframes ?? timeline.keyframes
        let times = (0..<frames.count).map { NSNumber(value: Double($0) / Double(frames.count - 1)) }
        let pairs: [(CAShapeLayer, [CGPath])] = [
            (fill, frames.map { IslandOutline.path($0, concave: concave) }),
            (mask, frames.map { IslandOutline.mask($0, concave: concave, hole: hole) }),
        ]
        for (layer, paths) in pairs {
            let animation = CAKeyframeAnimation(keyPath: "path")
            animation.values = paths
            animation.keyTimes = times
            animation.calculationMode = .linear
            animation.beginTime = timeline.begin
            animation.duration = timeline.duration
            animation.preferredFrameRateRange = Self.frameRate
            layer.add(animation, forKey: Self.morphKey)
        }
    }

    /// Reduce Motion: shows `state` by cross-fading from what is drawn now (a dissolve, so where the
    /// old and new shapes overlap nothing dims). No spring, no scale.
    /// Interrupting a morph, it starts from what is on screen: the model is first set to the
    /// presented shape, so removing the old animation never pops it back. A dissolve is never
    /// interrupted by another (`IslandMorphDriver` holds the latest target until it settles).
    func crossFade(to state: IslandMorphState, concave: Bool, hole: IslandMorphState?, duration: Double, at time: Double) {
        freezePresented()
        show(state, concave: concave, hole: hole)
        for layer in [fill, mask] {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = duration
            fade.beginTime = time
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fade.preferredFrameRateRange = Self.frameRate
            layer.add(fade, forKey: Self.transitionKey)
        }
    }

    /// The model takes what is presented now, for each layer with a morph (keyframe) animation in
    /// flight. A dissolve in flight is not read: its presentation layer is the model.
    private func freezePresented() {
        for layer in [fill, mask] where layer.animation(forKey: Self.morphKey) != nil {
            if let path = presentedPath(layer) { layer.path = path }
        }
    }

    /// Fades the fill in or out (the pill on a display without a notch appearing or leaving).
    /// Interrupting a fade, it starts from the opacity on screen (the presentation layer's), not
    /// from the model's end value: a pill shown again mid-fade never blinks.
    func setOpacity(_ opacity: Float, duration: Double?, at time: Double) {
        let fading = fill.animation(forKey: Self.fadeKey) != nil
        let from = (fading ? presentedOpacity(fill) : nil) ?? fill.opacity
        fill.removeAnimation(forKey: Self.fadeKey)
        fill.opacity = opacity
        guard let duration, from != opacity else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = opacity
        fade.beginTime = time
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fade.preferredFrameRateRange = Self.frameRate
        fill.add(fade, forKey: Self.fadeKey)
    }

    /// Drops every finished animation (Core Animation would on completion; doing it here keeps the
    /// idle state exact, on screen and in tests).
    func removeAnimations() {
        for layer in [fill, mask] {
            layer.removeAnimation(forKey: Self.morphKey)
            layer.removeAnimation(forKey: Self.transitionKey)
            layer.removeAnimation(forKey: Self.fadeKey)
        }
    }

    var isAnimating: Bool { [fill, mask].contains { $0.animationKeys()?.isEmpty == false } }
}

/// Runs the Island's shape: morphs it on the shared springs from wherever it is (position and
/// velocity kept on a retarget), grows the panel before a morph needs the room and shrinks it to
/// the settled shape's bounding box once the morph has settled (one one-shot, nothing per frame).
/// Idle: no animation, no timer, no display link.
@MainActor final class IslandMorphDriver {
    let layers = IslandMorphLayers()
    /// Moves the panel to a frame (global). Called inside the transaction that lays the layers out
    /// for it, before the first frame of a morph that needs it.
    var placePanel: @MainActor (CGRect) -> Void = { _ in }
    /// Runs one change of the panel frame and the layers as a single commit, so the window and
    /// what it draws land on the same frame (`IslandFrameCommit.appKit`); tests count commits.
    var commit: IslandFrameCommit = .appKit

    private(set) var timeline = IslandMorphTimeline(resting: IslandMorphState.pillSeed)
    private(set) var panelFrame: CGRect = .null
    private var anchor: CGPoint = .zero
    private var concave = true
    private var hole: IslandMorphState?
    private var scale: CGFloat = 1
    private let scheduler: any OneShotScheduling
    private let now: @MainActor () -> Double
    private var settleToken: ObservationToken?
    private var settled: (@MainActor () -> Void)?
    /// A Reduce Motion dissolve is running. It is never interrupted by another dissolve (that would
    /// pop): the latest target waits in `pending` and fades in when this one has settled.
    private var dissolving = false
    private var pending: (target: IslandMorphState, opacity: Float, settled: (@MainActor () -> Void)?,
                          onStart: (@MainActor () -> Void)?)?

    /// `now`: the Core Animation clock (`CACurrentMediaTime`) in the app; a fake one in tests.
    init(scheduler: any OneShotScheduling, now: @escaping @MainActor () -> Double = { CACurrentMediaTime() }) {
        self.scheduler = scheduler
        self.now = now
    }

    /// A morph (or cross-fade) is still running: its settle is pending.
    var isAnimating: Bool { settleToken != nil }

    /// The shape at `time` (now by default).
    func state(at time: Double? = nil) -> IslandMorphState { timeline.sample(at: time ?? now()).0 }

    /// Shows `state` at once, no motion (unlock, wake, a new display geometry, a hidden panel); the
    /// panel takes its bounding box.
    func jump(to state: IslandMorphState, geometry: IslandGeometry, opacity: Float = 1) {
        cancelSettle()
        adopt(geometry)
        timeline = IslandMorphTimeline(resting: state, at: now(), floor: hole)
        transaction {
            layers.removeAnimations()
            layers.setOpacity(opacity, duration: nil, at: 0)
            place(IslandPanelPlan.rest(state, anchor: anchor))
            layers.show(state, concave: concave, hole: hole)
        }
    }

    /// Morphs to `target` from the shape as it is now. `opacity` fades the fill with it (the pill).
    /// `settled` runs once it has settled and the panel has shrunk; a new morph replaces it.
    /// `onStart` runs when the shape starts moving to `target`: at once, or, when a running dissolve
    /// makes this one wait, together with the dissolve that follows it (so what the caller shows
    /// with the shape, the content and the hover area, never runs ahead of it). Only the latest
    /// waiting call's `onStart` runs.
    func morph(to target: IslandMorphState, reduceMotion: Bool, opacity: Float = 1,
               settled: (@MainActor () -> Void)? = nil, onStart: (@MainActor () -> Void)? = nil) {
        if reduceMotion, dissolving {
            pending = (target, opacity, settled, onStart)   // only the latest is kept
            self.settled = nil
            return
        }
        cancelSettle()
        dissolving = reduceMotion
        let time = now()
        let fades = layers.fill.opacity != opacity
        let duration: Double
        if reduceMotion {
            timeline = IslandMorphTimeline(resting: target, at: time, floor: hole)
            duration = IslandMotion.crossFade
            transaction {
                // The old shape stays in the frame until the fade is done.
                // Whole pixels, like the spring path's grow, so the window never sits on a fraction.
                let needed = IslandPanelPlan.outward(IslandPanelPlan.rest(target, anchor: anchor), anchor: anchor, scale: scale)
                let grown = panelFrame.union(needed)
                if !panelFrame.contains(grown) { place(grown) }
                layers.crossFade(to: target, concave: concave, hole: hole, duration: duration, at: time)
                layers.setOpacity(opacity, duration: duration, at: time)
            }
        } else {
            timeline = timeline.retarget(to: target, at: time)
            duration = max(timeline.duration, fades ? IslandMotion.crossFade : 0)
            let frames = timeline.keyframes   // once per morph: the panel's envelope and the layers'
            transaction {
                if let grown = IslandPanelPlan.grow(panelFrame, frames: frames, anchor: anchor, scale: scale) { place(grown) }
                layers.show(target, concave: concave, hole: hole, timeline: timeline, keyframes: frames)
                layers.setOpacity(opacity, duration: IslandMotion.crossFade, at: time)
            }
        }
        self.settled = settled
        if duration > 0 {
            settleToken = scheduler.schedule(after: duration, tolerance: .precise) { [weak self] in self?.settle() }
        } else {
            settle()
        }
        onStart?()
    }

    /// The morph is done: drop its animations, shrink the panel to the shape, idle.
    private func settle() {
        settleToken = nil
        dissolving = false
        timeline = IslandMorphTimeline(resting: timeline.target, at: now(), floor: hole)
        transaction {
            layers.removeAnimations()
            place(IslandPanelPlan.rest(timeline.target, anchor: anchor))
        }
        let settled = self.settled
        self.settled = nil
        if let next = pending {
            pending = nil
            morph(to: next.target, reduceMotion: true, opacity: next.opacity, settled: next.settled,
                  onStart: next.onStart)
            return
        }
        settled?()
    }

    func cancelSettle() {
        settleToken?.cancel()
        settleToken = nil
        settled = nil
        pending = nil
        dissolving = false
    }

    private func adopt(_ geometry: IslandGeometry) {
        anchor = geometry.morphAnchor
        concave = !geometry.usesPill
        hole = geometry.notchMorphState
        scale = geometry.scale
        layers.setScale(geometry.scale)
        panelFrame = .null   // relaid out for the new geometry
    }

    private func place(_ frame: CGRect) {
        guard frame != panelFrame else { return }
        panelFrame = frame
        layers.layout(frame: frame, anchor: anchor)
        placePanel(frame)
    }

    private func transaction(_ body: () -> Void) { commit.run(body) }
}

/// One atomic change of the panel's frame and its layers. AppKit commits a window frame change
/// and the layer tree together when both happen in one explicit transaction inside an animation
/// group (with no duration and no implicit animation): the panel never shows a frame of the new
/// size with the old shape, or the reverse. (`disableScreenUpdatesUntilFlush` is deprecated and
/// does nothing on macOS 15 and later.)
struct IslandFrameCommit {
    let run: @MainActor (_ body: () -> Void) -> Void

    @MainActor static let appKit = IslandFrameCommit { body in
        withoutActuallyEscaping(body) { body in
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                body()
                CATransaction.commit()
            }
        }
    }
}
