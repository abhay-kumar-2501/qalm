import AppKit
import CoreGraphics

/// The 120 pt circular loupe of the overlay (design spec 7.1): the frozen image around the
/// pointer at 4×, or 8× with a pixel grid while ⌃ is held. Drawn from the frozen frame in the
/// overlay's `draw(_:)`; shown after the pointer has been still for 150 ms (a cancellable
/// `Task.sleep`, no timer) or while a handle is dragged.
enum OCRLoupe {
    static let diameter: CGFloat = 120
    static let offset: CGFloat = 24
    static let magnification: CGFloat = 4
    static let gridMagnification: CGFloat = 8
    static let dwell: Duration = .milliseconds(150)

    /// Where the loupe sits: below-right of the pointer, flipped to the other side near an edge,
    /// kept inside `bounds` (view points, origin top-left).
    static func frame(pointer: CGPoint, bounds: CGRect) -> CGRect {
        var x = pointer.x + offset
        var y = pointer.y + offset
        if x + diameter > bounds.maxX { x = pointer.x - offset - diameter }
        if y + diameter > bounds.maxY { y = pointer.y - offset - diameter }
        x = min(max(x, bounds.minX), bounds.maxX - diameter)
        y = min(max(y, bounds.minY), bounds.maxY - diameter)
        return CGRect(x: x, y: y, width: diameter, height: diameter)
    }

    /// The image pixels shown: a square around the pointer whose side is the loupe diameter over
    /// the magnification, in image pixels (origin top-left), not clamped (the edge shows black).
    static func sourceRect(pointer: CGPoint, viewSize: CGSize, imageSize: CGSize, magnification: CGFloat) -> CGRect {
        guard viewSize.width > 0, viewSize.height > 0 else { return .zero }
        let scale = imageSize.width / viewSize.width
        let side = (diameter / magnification) * scale
        let center = CGPoint(x: pointer.x * scale, y: pointer.y * (imageSize.height / viewSize.height))
        return CGRect(x: (center.x - side / 2).rounded(.down), y: (center.y - side / 2).rounded(.down),
                      width: side.rounded(), height: side.rounded())
    }

    /// Draws the loupe into a flipped (top-left origin) context.
    static func draw(in context: CGContext, image: CGImage, pointer: CGPoint, bounds: CGRect, pixelGrid: Bool) {
        let frame = frame(pointer: pointer, bounds: bounds)
        let zoom = pixelGrid ? gridMagnification : magnification
        let imageSize = CGSize(width: image.width, height: image.height)
        let source = sourceRect(pointer: pointer, viewSize: bounds.size, imageSize: imageSize, magnification: zoom)
        let circle = CGPath(ellipseIn: frame, transform: nil)

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 4), blur: 14, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        context.addPath(circle)
        context.setFillColor(NSColor.black.cgColor)
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(circle)
        context.clip()
        let visible = source.intersection(CGRect(origin: .zero, size: imageSize))
        if !visible.isNull, visible.width >= 1, visible.height >= 1, let crop = image.cropping(to: visible) {
            // Place the visible part where it falls inside the (possibly off-image) source square.
            let ratio = frame.width / max(1, source.width)
            let dest = CGRect(x: frame.minX + (visible.minX - source.minX) * ratio,
                              y: frame.minY + (visible.minY - source.minY) * ratio,
                              width: visible.width * ratio, height: visible.height * ratio)
            context.interpolationQuality = .none
            context.saveGState()
            context.translateBy(x: dest.minX, y: dest.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(crop, in: CGRect(origin: .zero, size: dest.size))
            context.restoreGState()
            if pixelGrid {
                context.setStrokeColor(NSColor.black.withAlphaComponent(0.18).cgColor)
                context.setLineWidth(0.5)
                var gx = dest.minX
                while gx <= dest.maxX { context.move(to: CGPoint(x: gx, y: frame.minY)); context.addLine(to: CGPoint(x: gx, y: frame.maxY)); gx += ratio }
                var gy = dest.minY
                while gy <= dest.maxY { context.move(to: CGPoint(x: frame.minX, y: gy)); context.addLine(to: CGPoint(x: frame.maxX, y: gy)); gy += ratio }
                context.strokePath()
            }
            // The pixel under the pointer.
            let cell = max(ratio, 4)
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(1.5)
            context.stroke(CGRect(x: frame.midX - cell / 2, y: frame.midY - cell / 2, width: cell, height: cell))
        }
        context.restoreGState()

        context.addPath(circle)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        context.setLineWidth(2)
        context.strokePath()
    }
}
