import SwiftUI

/// The Island's one outline. On a notched display the top edge runs along the top of the screen
/// and the top-outer corners are concave "ears" that flare out into the menu bar (the body below
/// them is inset by `topRadius`), the bottom corners are convex. Without a notch it is a plain
/// rounded rectangle (the pill). Both radii animate with the size, so one spring morphs it.
///
/// With a `neckWidth` narrower than the shape, the part above `neckHeight` (the menu bar band)
/// keeps to that width, centered, and the shape widens only below it, through concave shoulders
/// (the expanded Island, B6). A neck as wide as the shape is the plain outline.
struct IslandShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var concaveTop: Bool
    var neckWidth: CGFloat = .greatestFiniteMagnitude
    var neckHeight: CGFloat = 0

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(topRadius, bottomRadius), AnimatablePair(neckWidth, neckHeight)) }
        set {
            topRadius = newValue.first.first
            bottomRadius = newValue.first.second
            neckWidth = newValue.second.first
            neckHeight = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        guard concaveTop else {
            let radius = min(bottomRadius, rect.height / 2, rect.width / 2)
            return Path(roundedRect: rect, cornerRadius: max(radius, 0), style: .continuous)
        }
        let w = rect.width, h = rect.height
        let top = min(max(topRadius, 0), w / 4, h / 2)
        // A neck needs room for its shoulders on both sides and under it; otherwise none.
        let neck = min(neckWidth, w)
        let inset = (w - neck) / 2
        if inset >= 2 * top, neckHeight > top, neckHeight + 2 * top < h {
            return neckPath(in: rect, top: top, neckLeft: rect.minX + inset, neckRight: rect.maxX - inset)
        }
        let bottom = min(max(bottomRadius, 0), h - top, (w - 2 * top) / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // Left ear: from the top edge, curving in and down to the body's side.
        path.addQuadCurve(to: CGPoint(x: rect.minX + top, y: rect.minY + top),
                          control: CGPoint(x: rect.minX + top, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + top, y: rect.maxY - bottom))
        path.addQuadCurve(to: CGPoint(x: rect.minX + top + bottom, y: rect.maxY),
                          control: CGPoint(x: rect.minX + top, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - top - bottom, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - top, y: rect.maxY - bottom),
                          control: CGPoint(x: rect.maxX - top, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - top, y: rect.minY + top))
        // Right ear.
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY),
                          control: CGPoint(x: rect.maxX - top, y: rect.minY))
        path.closeSubpath()
        return path
    }

    /// The narrow neck in the band (with its ears), concave shoulders out to the body, then the
    /// body with convex corners.
    private func neckPath(in rect: CGRect, top: CGFloat, neckLeft: CGFloat, neckRight: CGFloat) -> Path {
        let neckBottom = rect.minY + neckHeight
        let bodyTop = top
        let bottom = min(max(bottomRadius, 0), (rect.maxY - neckBottom - bodyTop), rect.width / 2 - 1)
        var path = Path()
        path.move(to: CGPoint(x: neckLeft, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: neckLeft + top, y: rect.minY + top), control: CGPoint(x: neckLeft + top, y: rect.minY))
        path.addLine(to: CGPoint(x: neckLeft + top, y: neckBottom - top))
        // Left shoulder: concave, out to the body's top edge.
        path.addQuadCurve(to: CGPoint(x: neckLeft, y: neckBottom), control: CGPoint(x: neckLeft + top, y: neckBottom))
        path.addLine(to: CGPoint(x: rect.minX + bodyTop, y: neckBottom))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: neckBottom + bodyTop), control: CGPoint(x: rect.minX, y: neckBottom))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - bottom))
        path.addQuadCurve(to: CGPoint(x: rect.minX + bottom, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - bottom, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - bottom), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: neckBottom + bodyTop))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - bodyTop, y: neckBottom), control: CGPoint(x: rect.maxX, y: neckBottom))
        path.addLine(to: CGPoint(x: neckRight, y: neckBottom))
        path.addQuadCurve(to: CGPoint(x: neckRight - top, y: neckBottom - top), control: CGPoint(x: neckRight - top, y: neckBottom))
        path.addLine(to: CGPoint(x: neckRight - top, y: rect.minY + top))
        path.addQuadCurve(to: CGPoint(x: neckRight, y: rect.minY), control: CGPoint(x: neckRight - top, y: rect.minY))
        path.closeSubpath()
        return path
    }
}
