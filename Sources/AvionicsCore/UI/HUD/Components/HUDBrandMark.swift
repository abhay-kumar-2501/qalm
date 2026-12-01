import AppKit
import SwiftUI

/// The brand mark (spec 5.5): an attitude-indicator glyph. A circle with its lower half shaded,
/// a level horizon line, and a small fixed aircraft symbol (a short bar with a centre dot).
/// Static: the horizon is always level.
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

    /// A template `NSImage` (`isTemplate == true`, `size` x `size` points) for the status item.
    /// Drawn with Core Graphics, resolution independent.
    public static func templateImage(size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            draw(in: ctx, rect: rect)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Draws the mark into `rect` (origin bottom-left, y up). Black at varying alpha: template
    /// images only use alpha.
    static func draw(in ctx: CGContext, rect: CGRect) {
        let d = min(rect.width, rect.height)
        let stroke = max(1, d / 12)
        let circle = CGRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d)
            .insetBy(dx: stroke / 2, dy: stroke / 2)
        let horizonY = circle.midY + circle.height * 0.08
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
        ctx.setLineWidth(stroke)
        // Ground: the part of the disc below the horizon.
        ctx.saveGState()
        ctx.addEllipse(in: circle)
        ctx.clip()
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.4))
        ctx.fill(CGRect(x: circle.minX, y: circle.minY, width: circle.width, height: horizonY - circle.minY))
        ctx.restoreGState()
        ctx.strokeEllipse(in: circle)
        // Horizon, edge to edge.
        ctx.move(to: CGPoint(x: circle.minX, y: horizonY))
        ctx.addLine(to: CGPoint(x: circle.maxX, y: horizonY))
        ctx.strokePath()
        // Aircraft: a short bar with a centre dot, fixed below the horizon.
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        let barWidth = circle.width * 0.5
        let barY = circle.midY - circle.height * 0.14
        ctx.fill(CGRect(x: circle.midX - barWidth / 2, y: barY - stroke / 2, width: barWidth, height: stroke))
        let dot = stroke * 1.6
        ctx.fillEllipse(in: CGRect(x: circle.midX - dot / 2, y: barY - dot / 2, width: dot, height: dot))
        ctx.restoreGState()
    }
}
