import AppKit
import SwiftUI

/// The brand mark: the ripple (BRAND.md sections 5 and 8). A solid drop and rings that grow
/// thinner and fainter outward. Static: rings never pulse in place; for motion use `HUDRipple`.
///
/// Below 24 pt the menu bar glyph's geometry is used (drop 1.75, rings 4.5 and 7.75 on an 18 pt
/// canvas, outer ring 55%); from 24 pt the mark's geometry (drop 44, rings 124/30 and 216/22 at
/// 50% on a 512 grid). Under 12 pt only the drop and one ring are drawn.
public struct HUDBrandMark: View {
    public var size: CGFloat
    public var tint: HUDTint

    public init(size: CGFloat = 14, tint: HUDTint = .accent) {
        self.size = size
        self.tint = tint
    }

    public var body: some View {
        Image(nsImage: Self.templateImage(size: size))
            .renderingMode(.template)
            .foregroundStyle(tint.color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// A template `NSImage` (`isTemplate == true`, `size` x `size` points) drawn with Core
    /// Graphics, resolution independent.
    public static func templateImage(size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: ctx, rect: rect)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The status item's glyph: an 18 x 18 pt template image (BRAND.md section 8). The shell sets
    /// it as the status button's image; macOS colours it for light, dark and selected states.
    public static func menuBarTemplateImage() -> NSImage { templateImage(size: 18) }

    /// One ring of the mark in unit coordinates (radius and stroke as fractions of the width).
    struct Ring: Equatable { var radius: CGFloat; var stroke: CGFloat; var alpha: CGFloat }

    /// The drop radius and rings for a size, as fractions of the width.
    static func geometry(size: CGFloat) -> (drop: CGFloat, rings: [Ring]) {
        if size >= 24 {
            return (44 / 512, [Ring(radius: 124 / 512, stroke: 30 / 512, alpha: 1),
                               Ring(radius: 216 / 512, stroke: 22 / 512, alpha: 0.5)])
        }
        let g: [Ring] = [Ring(radius: 4.5 / 18, stroke: 1.25 / 18, alpha: 1),
                         Ring(radius: 7.75 / 18, stroke: 1.25 / 18, alpha: 0.55)]
        return (1.75 / 18, size < 12 ? [g[0]] : g)
    }

    /// Draws the mark into `rect` (origin bottom-left, y up). Black at varying alpha: template
    /// images only use alpha.
    static func draw(in ctx: CGContext, rect: CGRect) {
        let d = min(rect.width, rect.height)
        let g = geometry(size: d)
        let c = CGPoint(x: rect.midX, y: rect.midY)
        ctx.saveGState()
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        let r = g.drop * d
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        for ring in g.rings {
            ctx.setStrokeColor(CGColor(gray: 0, alpha: ring.alpha))
            ctx.setLineWidth(max(ring.stroke * d, 0.75))
            let rr = ring.radius * d
            ctx.strokeEllipse(in: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2))
        }
        ctx.restoreGState()
    }
}
