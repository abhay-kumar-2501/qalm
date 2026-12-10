import CoreGraphics
import QalmCore

/// One display's hardware notch, measured from the screen itself (design spec 2, B1), never
/// assumed: the cutout runs from the right end of `auxiliaryTopLeftArea` to the left end of
/// `auxiliaryTopRightArea`, `safeAreaInsets.top` tall, with its edges on the display's pixel grid
/// (`backingScaleFactor`). Every Island shape is mirrored about `centerX`, the cutout's own center,
/// which need not be the screen's.
///
/// A display without a notch gets a virtual one: zero width, centered on the screen, menu-bar
/// tall. It only gives the centerline; the pill keeps its own place under the menu bar.
struct NotchMetrics: Sendable, Equatable {
    /// The cutout (global AppKit coordinates), its edges on the pixel grid, snapped inward.
    var rect: CGRect
    /// Points to pixels (`NSScreen.backingScaleFactor`).
    var scale: CGFloat
    /// The cutout's bottom corner radius (`bottomRadius(height:scale:)`).
    var bottomRadius: CGFloat
    /// True on a display without a notch.
    var isVirtual: Bool

    /// The centerline every shape is mirrored about.
    var centerX: CGFloat { rect.midX }

    /// The measured cutout, or the virtual one when `notch` is nil.
    init(notch: NotchInfo?, frame: CGRect, bandHeight: CGFloat, scale: CGFloat) {
        let scale = scale > 0 ? scale : 1
        self.scale = scale
        func align(_ value: CGFloat, _ rule: FloatingPointRoundingRule) -> CGFloat { (value * scale).rounded(rule) / scale }
        if let notch {
            // Snapped inward: the black shape never pokes past the cutout by a pixel.
            let minX = align(notch.rect.minX, .up), maxX = align(notch.rect.maxX, .down)
            let height = align(notch.rect.height, .down)
            rect = CGRect(x: minX, y: frame.maxY - height, width: max(0, maxX - minX), height: height)
            isVirtual = false
        } else {
            let height = align(bandHeight, .toNearestOrAwayFromZero)
            rect = CGRect(x: frame.midX, y: frame.maxY - height, width: 0, height: height)
            isVirtual = true
        }
        bottomRadius = Self.bottomRadius(height: rect.height, scale: scale)
    }

    /// The hardware's bottom corner radius for a cutout `height` points tall. macOS has no API for
    /// it. The cutout is a fixed number of pixels, so in a scaled mode ("More Space", "Larger
    /// Text") its radius scales with its height in points: one ratio, 10 pt at the default 32 pt
    /// height, on the pixel grid.
    static func bottomRadius(height: CGFloat, scale: CGFloat) -> CGFloat {
        let scale = scale > 0 ? scale : 1
        return (height * IslandConstants.notchRadiusRatio * scale).rounded() / scale
    }
}
