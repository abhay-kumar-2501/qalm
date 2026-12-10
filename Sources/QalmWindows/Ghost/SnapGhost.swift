import AppKit
import QuartzCore

/// Shows where a snapped window landed (design spec 4.2). Frames are AX.
@MainActor protocol SnapGhostPresenting: AnyObject {
    /// One ghost travelling from `from` to `to`; `delay` staggers layout ghosts. A new call while
    /// one is running retargets it from where it is on screen.
    func show(from: CGRect?, to: CGRect, delay: TimeInterval)
    /// Several ghosts at once (a layout), staggered 20 ms, at most 12.
    func showMany(_ moves: [WindowMove])
    /// Removes every ghost at once.
    func hide()
}

/// One window moved by a layout: its frame before and after (AX).
struct WindowMove: Equatable, Sendable {
    var from: CGRect?
    var to: CGRect
}

extension SnapGhostPresenting {
    func show(from: CGRect?, to: CGRect) { show(from: from, to: to, delay: 0) }

    func showMany(_ moves: [WindowMove]) {
        for (index, move) in moves.enumerated() {
            guard let delay = GhostGeometry.staggerDelay(index: index) else { break }
            show(from: move.from, to: move.to, delay: delay)
        }
    }
}

/// The panel that carries a ghost: borderless, never key or main, transparent to the mouse for
/// its whole life, above normal windows and on every Space.
final class SnapGhostPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true            // before `level`: it resets the level to .floating
        ignoresMouseEvents = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        let view = SnapGhostContentView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var ghostView: SnapGhostContentView? { contentView as? SnapGhostContentView }
}

/// Layer-backed content: one `CAShapeLayer` and the optional size capsule. Never hit-testable.
final class SnapGhostContentView: NSView {
    let shape = CAShapeLayer()
    let label = NSTextField(labelWithString: "")
    let capsule = NSVisualEffectView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        shape.lineWidth = 2
        shape.actions = ["path": NSNull(), "opacity": NSNull(), "position": NSNull(), "bounds": NSNull()]
        layer?.addSublayer(shape)

        capsule.material = .popover
        capsule.blendingMode = .behindWindow
        capsule.state = .active
        capsule.wantsLayer = true
        capsule.layer?.cornerRadius = 11
        capsule.layer?.masksToBounds = true
        capsule.isHidden = true
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize,
                                                weight: .regular)
        label.textColor = .labelColor
        label.alignment = .center
        capsule.addSubview(label)
        addSubview(capsule)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The ghost is decoration: no point of it takes a click.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func applyColours() {
        let accent = NSColor.controlAccentColor
        shape.fillColor = accent.withAlphaComponent(0.10).cgColor
        shape.strokeColor = accent.withAlphaComponent(0.70).cgColor
    }

    /// Shows "960 × 1080" centred on `rect`, or hides the capsule.
    func setSizeLabel(_ text: String?, centredIn rect: CGRect) {
        guard let text else {
            capsule.isHidden = true
            return
        }
        label.stringValue = text
        label.sizeToFit()
        let width = ceil(label.frame.width) + 20
        let height: CGFloat = 22
        guard rect.width > width + 8, rect.height > height + 8 else {
            capsule.isHidden = true
            return
        }
        capsule.frame = CGRect(x: (rect.midX - width / 2).rounded(), y: (rect.midY - height / 2).rounded(),
                               width: width, height: height)
        label.frame = CGRect(x: 0, y: (height - label.frame.height) / 2, width: width, height: label.frame.height)
        capsule.isHidden = false
    }
}

/// The live ghost. One panel is kept and reused for snaps; a layout borrows extra panels that are
/// dropped as soon as their animation ends. Nothing runs between ghosts: no timers, no observers.
/// Core Animation runs the spring in the render server, so there is no main-thread work per frame.
@MainActor final class SnapGhost: SnapGhostPresenting {
    /// Spring of spec 4.2: settles in about 0.32 s with one small overshoot.
    nonisolated static let mass: CGFloat = 1
    nonisolated static let stiffness: CGFloat = 420
    nonisolated static let damping: CGFloat = 34
    nonisolated static let travelDuration: CFTimeInterval = 0.34
    nonisolated static let hold: CFTimeInterval = 0.08
    nonisolated static let fadeDuration: CFTimeInterval = 0.22
    /// Reduce Motion: an outline at the destination for this long.
    nonisolated static let reducedDuration: CFTimeInterval = 0.18
    /// Under the 0.65 s budget.
    nonisolated static var totalDuration: CFTimeInterval { travelDuration + hold + fadeDuration }

    private let screens: any ScreenProviding
    private let showsSizeLabel: @MainActor () -> Bool
    private let reduceMotion: @MainActor () -> Bool

    @MainActor private final class Slot {
        let panel = SnapGhostPanel()
        var generation = 0
        var running = false
    }

    private var main: Slot?
    private var borrowed: [Slot] = []
    /// Extra panels held for delayed ghosts (tests assert none are left behind).
    var borrowedCount: Int { borrowed.count }

    init(screens: any ScreenProviding, showsSizeLabel: @escaping @MainActor () -> Bool,
         reduceMotion: @escaping @MainActor () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.screens = screens
        self.showsSizeLabel = showsSizeLabel
        self.reduceMotion = reduceMotion
    }

    /// The reusable panel (created on first use).
    var panel: SnapGhostPanel {
        let slot = main ?? Slot()
        main = slot
        return slot.panel
    }

    func show(from: CGRect?, to: CGRect, delay: TimeInterval) {
        if delay > 0 {
            let slot = Slot()
            borrowed.append(slot)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, self.borrowed.contains(where: { $0 === slot }) else { return }
                self.run(slot, from: from, to: to)
                // Nothing to draw (no plan): finish() will never run, so let the panel go now.
                if !slot.running { self.borrowed.removeAll { $0 === slot } }
            }
            return
        }
        let slot = main ?? Slot()
        main = slot
        run(slot, from: from, to: to)
    }

    func hide() {
        for slot in [main].compactMap({ $0 }) + borrowed {
            slot.generation += 1
            slot.running = false
            slot.panel.ghostView?.shape.removeAllAnimations()
            slot.panel.orderOut(nil)
        }
        borrowed.removeAll()
    }

    private func run(_ slot: Slot, from: CGRect?, to: CGRect) {
        let reduced = reduceMotion()
        guard let plan = GhostGeometry.plan(from: from, to: to, screens: screens.screens, travel: !reduced),
              let view = slot.panel.ghostView else { return }
        let panel = slot.panel

        // Retarget: start from where the running ghost is on screen, in the new panel's coordinates.
        var startPath: CGPath?
        if slot.running, !reduced, let presented = view.shape.presentation()?.path ?? view.shape.path {
            var shift = CGAffineTransform(translationX: panel.frame.minX - plan.panelFrame.minX,
                                          y: panel.frame.minY - plan.panelFrame.minY)
            startPath = presented.copy(using: &shift)
        } else if let start = plan.start {
            startPath = Self.path(start)
        }
        let endPath = Self.path(plan.end)

        slot.generation += 1
        let generation = slot.generation
        slot.running = true

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(plan.panelFrame, display: false)
        view.frame = CGRect(origin: .zero, size: plan.panelFrame.size)
        view.shape.frame = view.bounds
        view.applyColours()
        view.shape.removeAllAnimations()
        view.shape.path = endPath
        view.shape.opacity = 0
        view.setSizeLabel(showsSizeLabel() ? GhostGeometry.sizeText(to) : nil, centredIn: plan.end)
        view.capsule.alphaValue = 1
        CATransaction.commit()
        panel.orderFrontRegardless()

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak slot] in
            MainActor.assumeIsolated {
                guard let self, let slot, slot.generation == generation else { return }
                self.finish(slot)
            }
        }
        let now = CACurrentMediaTime()
        if reduced {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, 0.6, 1]
            fade.duration = Self.reducedDuration
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            view.shape.add(fade, forKey: "fade")
        } else {
            if let startPath {
                let spring = CASpringAnimation(keyPath: "path")
                spring.mass = Self.mass
                spring.stiffness = Self.stiffness
                spring.damping = Self.damping
                spring.fromValue = startPath
                spring.toValue = endPath
                spring.duration = min(spring.settlingDuration, Self.travelDuration)
                view.shape.add(spring, forKey: "travel")
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.beginTime = now + Self.travelDuration + Self.hold
            fade.duration = Self.fadeDuration
            fade.fillMode = .both
            fade.isRemovedOnCompletion = false
            view.shape.add(fade, forKey: "fade")
        }
        // The capsule follows the shape's fade.
        if !view.capsule.isHidden, let capsuleLayer = view.capsule.layer, let fade = view.shape.animation(forKey: "fade") {
            capsuleLayer.removeAllAnimations()
            capsuleLayer.add(fade, forKey: "fade")
        }
        CATransaction.commit()
    }

    private func finish(_ slot: Slot) {
        slot.running = false
        slot.panel.ghostView?.shape.removeAllAnimations()
        slot.panel.ghostView?.capsule.layer?.removeAllAnimations()
        slot.panel.orderOut(nil)
        borrowed.removeAll { $0 === slot }
    }

    static func path(_ rect: CGRect) -> CGPath {
        let radius = min(GhostGeometry.cornerRadius, rect.width / 2, rect.height / 2)
        return CGPath(roundedRect: rect, cornerWidth: max(radius, 0), cornerHeight: max(radius, 0), transform: nil)
    }
}
