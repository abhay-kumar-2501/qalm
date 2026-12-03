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
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var concaveTop: Bool
    var neckMinX: CGFloat = 0
    var neckWidth: CGFloat = .greatestFiniteMagnitude
    var neckHeight: CGFloat = .greatestFiniteMagnitude

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>,
                                       AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get {
            AnimatablePair(AnimatablePair(topRadius, bottomRadius),
                           AnimatablePair(neckMinX, AnimatablePair(neckWidth, neckHeight)))
        }
        set {
            topRadius = newValue.first.first
            bottomRadius = newValue.first.second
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
        let top = max(0, min(topRadius, w / 4, h / 2))
        let bottom = max(0, min(bottomRadius, h - top, (w - 2 * top) / 2))
        // How far the neck stands in from each side (0: no neck on that side).
        let insetLeft = min(max(neckMinX, 0), w / 2)
        let insetRight = min(max(w - neckMinX - min(neckWidth, w), 0), w / 2)
        // Where the neck ends, kept inside the shape so the body below it is never negative.
        let neckBottom = min(max(neckHeight, top), h - bottom)

        // One side's x positions, measured inward from that side's edge: the neck's top corner,
        // the neck's side, the body's side; and the shoulder and body-corner radii. With no inset
        // the body side is where the plain outline's side is (inset by the ear), so it is the plain
        // outline exactly; as the inset grows the body reaches the edge and the shoulders appear.
        func side(_ inset: CGFloat) -> (neckTop: CGFloat, neckSide: CGFloat, body: CGFloat, shoulder: CGFloat, corner: CGFloat) {
            let neckSide = inset + top
            let body = max(0, top - inset)
            let gap = neckSide - body
            let shoulder = max(0, min(top, gap / 2, neckBottom - top))
            let corner = max(0, min(top, gap / 2, h - bottom - neckBottom))
            return (inset, neckSide, body, shoulder, corner)
        }
        let l = side(insetLeft)
        let r = side(insetRight)
        let x0 = rect.minX, x1 = rect.maxX, y0 = rect.minY
        let yNeck = y0 + neckBottom, yBottom = rect.maxY
        let bodyWidth = (x1 - r.body) - (x0 + l.body)
        let b = max(0, min(bottom, bodyWidth / 2))

        var path = Path()
        path.move(to: CGPoint(x: x0 + l.neckTop, y: y0))
        // Left ear, down the neck, the shoulder out to the body, down the body.
        path.addQuadCurve(to: CGPoint(x: x0 + l.neckSide, y: y0 + top), control: CGPoint(x: x0 + l.neckSide, y: y0))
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
        path.addLine(to: CGPoint(x: x1 - r.neckSide, y: y0 + top))
        path.addQuadCurve(to: CGPoint(x: x1 - r.neckTop, y: y0), control: CGPoint(x: x1 - r.neckSide, y: y0))
        path.closeSubpath()
        return path
    }
}
