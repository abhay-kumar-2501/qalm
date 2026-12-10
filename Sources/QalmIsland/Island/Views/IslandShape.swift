import SwiftUI

/// The Island's one outline. On a notched display the top edge runs along the top of the screen
/// and the top-outer corners are concave "ears" that flare out into the menu bar (the body below
/// them is inset by `topRadius`), the bottom corners are convex. Without a notch it is a plain
/// rounded rectangle (the pill). Every parameter animates with the size, so one spring morphs it.
///
/// The neck (`neckMinX`, `neckWidth`, `neckHeight`, in the shape's own coordinates) is the part
/// inside the menu bar band: above `neckHeight` the outline keeps to the neck, below it the body
/// takes the full width, joined by concave shoulders (the expanded Island, B6). A neck as wide and
/// as tall as the shape is the plain outline, and every shape in between is continuous, so the
/// shoulders grow and melt away smoothly instead of popping.
struct IslandShape: Shape {
    /// The top-left ear (and the top-right one unless `topRadiusRight` is set).
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var concaveTop: Bool
    var neckMinX: CGFloat = 0
    var neckWidth: CGFloat = .greatestFiniteMagnitude
    var neckHeight: CGFloat = .greatestFiniteMagnitude
    /// The top-right ear when it differs (a side with no wing and little room keeps the bare
    /// notch edge, V2); nil: the same as `topRadius`.
    var topRadiusRight: CGFloat?

    init(topRadius: CGFloat, bottomRadius: CGFloat, concaveTop: Bool, neckMinX: CGFloat = 0,
         neckWidth: CGFloat = .greatestFiniteMagnitude, neckHeight: CGFloat = .greatestFiniteMagnitude,
         topRadiusRight: CGFloat? = nil) {
        self.topRadius = topRadius
        self.bottomRadius = bottomRadius
        self.concaveTop = concaveTop
        self.neckMinX = neckMinX
        self.neckWidth = neckWidth
        self.neckHeight = neckHeight
        self.topRadiusRight = topRadiusRight
    }

    /// The outline `spec` describes.
    init(spec: IslandShapeSpec) {
        self.init(topRadius: spec.topRadius, bottomRadius: spec.bottomRadius, concaveTop: spec.concaveTop,
                  neckMinX: spec.neck?.minX ?? 0, neckWidth: spec.neck?.width ?? spec.size.width,
                  neckHeight: spec.neck?.height ?? spec.size.height, topRadiusRight: spec.rightTopRadius)
    }

    private var rightRadius: CGFloat { topRadiusRight ?? topRadius }

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>,
                                       AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get {
            AnimatablePair(AnimatablePair(topRadius, AnimatablePair(rightRadius, bottomRadius)),
                           AnimatablePair(neckMinX, AnimatablePair(neckWidth, neckHeight)))
        }
        set {
            topRadius = newValue.first.first
            topRadiusRight = newValue.first.second.first
            bottomRadius = newValue.first.second.second
            neckMinX = newValue.second.first
            neckWidth = newValue.second.second.first
            neckHeight = newValue.second.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        guard concaveTop else {
            let radius = min(bottomRadius, rect.height / 2, rect.width / 2)
            return Path(roundedRect: rect, cornerRadius: max(radius, 0), style: .continuous)
        }
        let w = rect.width, h = rect.height
        let topLeft = max(0, min(topRadius, w / 4, h / 2))
        let topRight = max(0, min(rightRadius, w / 4, h / 2))
        let top = max(topLeft, topRight)
        let bottom = max(0, min(bottomRadius, h - top, (w - topLeft - topRight) / 2))
        // How far the neck stands in from each side (0: no neck on that side).
        let insetLeft = min(max(neckMinX, 0), w / 2)
        // Both from the unclamped neck, so a neck that overshoots (a spring past its end) is cut
        // by the same amount on each side: mirrored whatever the neck's extent.
        let insetRight = min(max(w - neckMinX - neckWidth, 0), w / 2)
        // Where the neck ends, kept inside the shape so the body below it is never negative.
        let neckBottom = min(max(neckHeight, top), h - bottom)

        // One side's x positions, measured inward from that side's edge: the neck's top corner,
        // the neck's side, the body's side; and the shoulder and body-corner radii. With no inset
        // the body side is where the plain outline's side is (inset by the ear), so it is the plain
        // outline exactly; as the inset grows the body reaches the edge and the shoulders appear.
        func side(_ inset: CGFloat, ear: CGFloat) -> (neckTop: CGFloat, neckSide: CGFloat, body: CGFloat, shoulder: CGFloat,
                                                      corner: CGFloat, ear: CGFloat) {
            let neckSide = inset + ear
            let body = max(0, ear - inset)
            let gap = neckSide - body
            let shoulder = max(0, min(ear, gap / 2, neckBottom - ear))
            let corner = max(0, min(ear, gap / 2, h - bottom - neckBottom))
            return (inset, neckSide, body, shoulder, corner, ear)
        }
        let l = side(insetLeft, ear: topLeft)
        let r = side(insetRight, ear: topRight)
        let x0 = rect.minX, x1 = rect.maxX, y0 = rect.minY
        let yNeck = y0 + neckBottom, yBottom = rect.maxY
        let bodyWidth = (x1 - r.body) - (x0 + l.body)
        let b = max(0, min(bottom, bodyWidth / 2))

        var path = Path()
        path.move(to: CGPoint(x: x0 + l.neckTop, y: y0))
        // Left ear, down the neck, the shoulder out to the body, down the body.
        path.addQuadCurve(to: CGPoint(x: x0 + l.neckSide, y: y0 + l.ear), control: CGPoint(x: x0 + l.neckSide, y: y0))
        path.addLine(to: CGPoint(x: x0 + l.neckSide, y: yNeck - l.shoulder))
        path.addQuadCurve(to: CGPoint(x: x0 + l.neckSide - l.shoulder, y: yNeck), control: CGPoint(x: x0 + l.neckSide, y: yNeck))
        path.addLine(to: CGPoint(x: x0 + l.body + l.corner, y: yNeck))
        path.addQuadCurve(to: CGPoint(x: x0 + l.body, y: yNeck + l.corner), control: CGPoint(x: x0 + l.body, y: yNeck))
        path.addLine(to: CGPoint(x: x0 + l.body, y: yBottom - b))
        path.addQuadCurve(to: CGPoint(x: x0 + l.body + b, y: yBottom), control: CGPoint(x: x0 + l.body, y: yBottom))
        // Bottom edge, then the right side back up, mirrored.
        path.addLine(to: CGPoint(x: x1 - r.body - b, y: yBottom))
        path.addQuadCurve(to: CGPoint(x: x1 - r.body, y: yBottom - b), control: CGPoint(x: x1 - r.body, y: yBottom))
        path.addLine(to: CGPoint(x: x1 - r.body, y: yNeck + r.corner))
        path.addQuadCurve(to: CGPoint(x: x1 - r.body - r.corner, y: yNeck), control: CGPoint(x: x1 - r.body, y: yNeck))
        path.addLine(to: CGPoint(x: x1 - r.neckSide + r.shoulder, y: yNeck))
        path.addQuadCurve(to: CGPoint(x: x1 - r.neckSide, y: yNeck - r.shoulder), control: CGPoint(x: x1 - r.neckSide, y: yNeck))
        path.addLine(to: CGPoint(x: x1 - r.neckSide, y: y0 + r.ear))
        path.addQuadCurve(to: CGPoint(x: x1 - r.neckTop, y: y0), control: CGPoint(x: x1 - r.neckSide, y: y0))
        path.closeSubpath()
        return path
    }
}

/// The region content may draw in (B3): the whole frame less the hardware cutout, which sits at
/// the top, centered (every shape is centered on the notch and its top edge is the screen's).
/// The frame animates with the shape and the hole is placed from it in every frame, so no glyph is
/// ever under the cutout, nor slides under it during a morph.
struct IslandNotchCutout: Shape {
    /// The cutout's size; `.zero` (no notch) leaves the whole frame.
    var notch: CGSize

    /// The cutout inside a frame of `size`.
    static func hole(in size: CGSize, notch: CGSize) -> CGRect {
        CGRect(x: (size.width - notch.width) / 2, y: 0, width: notch.width, height: notch.height)
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        // Kept inside the frame, so even-odd filling never adds area outside it.
        let hole = Self.hole(in: rect.size, notch: notch).offsetBy(dx: rect.minX, dy: rect.minY).intersection(rect)
        if !hole.isNull, hole.width > 0, hole.height > 0 { path.addRect(hole) }
        return path
    }
}

extension View {
    /// Masks the content out of the hardware cutout (`IslandNotchCutout`). No mask (and no
    /// offscreen pass) on a display without one: the choice is fixed per display, so content
    /// identity never flips. The closed mode keeps it: content leaving during the shrink to the
    /// notch must stay out of the cutout.
    @ViewBuilder func islandNotchClip(_ notch: CGSize?) -> some View {
        if let notch, notch.width > 0, notch.height > 0 {
            mask { IslandNotchCutout(notch: notch).fill(style: FillStyle(eoFill: true)) }
        } else {
            self
        }
    }
}
