import AppKit
import QalmCore

/// How the readout looks in the menu bar (telemetry spec 8.1, 2.2): the system font with tabular
/// digits and the system state colours. Cells are drawn by `ReadoutImage`; the ring of the
/// `glyph` level by `ReadoutRing`.
enum ReadoutStyle {
    /// System font, 12 pt medium, tabular digits (replaces SF Mono).
    static var font: NSFont { ReadoutCellLayout.valueFont }

    /// Side of the single ring glyph used at the `glyph` level.
    static let ringSize: CGFloat = 16

    /// The tint for a state: nil for normal (the menu bar's own ink), else the system orange or red.
    static func color(for state: MetricState) -> NSColor? {
        switch state {
        case .normal: nil
        case .caution: .systemOrange
        case .warning: .systemRed
        }
    }
}

/// The 16 pt ring glyph of the `glyph` level: a gauge ring for the first field.
enum ReadoutRing {
    /// Fraction of the gauge scale (0...1), nil without a value or a range.
    static func fraction(value: Double?, range: ClosedRange<Double>?) -> Double? {
        guard let value, value.isFinite, let range, range.upperBound > range.lowerBound else { return nil }
        return min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }

    /// A template image (drawn in the menu bar's own colour): a faint full ring and a stronger arc
    /// from 12 o'clock clockwise for `fraction`. Without a fraction, the ring alone.
    @MainActor static func image(fraction: Double?) -> NSImage {
        let size = NSSize(width: ReadoutStyle.ringSize, height: ReadoutStyle.ringSize)
        let image = NSImage(size: size, flipped: false) { rect in
            let lineWidth: CGFloat = 2
            let inset = rect.insetBy(dx: lineWidth / 2 + 1, dy: lineWidth / 2 + 1)
            let center = NSPoint(x: inset.midX, y: inset.midY)
            let radius = inset.width / 2

            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            track.lineWidth = lineWidth
            NSColor.black.withAlphaComponent(fraction == nil ? 1 : 0.35).setStroke()
            track.stroke()

            if let fraction, fraction > 0 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: center, radius: radius, startAngle: 90,
                              endAngle: 90 - 360 * fraction, clockwise: true)
                arc.lineWidth = lineWidth
                arc.lineCapStyle = .round
                NSColor.black.setStroke()
                arc.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
