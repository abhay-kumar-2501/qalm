import AppKit
import QalmCore

/// How the readout looks in the menu bar (spec 8.1).
///
/// Colours come only from the HUD tokens (`HUDTint.caution` and `.warning`); normal text sets no
/// foreground colour, so the status button draws it in the menu bar's own colour and it follows
/// light and dark bars.
enum ReadoutStyle {
    /// SF Mono 11 pt medium (digits are fixed-width in the monospaced design).
    /// CORE CHANGE REQUEST: `HUDTheme.typography` has no AppKit font token for the menu bar
    /// readout. This is the only font defined outside the theme; replace it with the token when
    /// Core adds one.
    static var font: NSFont { NSFont.monospacedSystemFont(ofSize: 11, weight: .medium) }

    /// Side of the single ring glyph used at the `glyph` level.
    static let ringSize: CGFloat = 16

    /// The tint for a state: nil for normal (the menu bar's own text colour).
    static func color(for state: MetricState) -> NSColor? {
        switch state {
        case .normal: nil
        case .caution: nsColor(HUDTint.caution.hex)
        case .warning: nsColor(HUDTint.warning.hex)
        }
    }

    static func nsColor(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1)
    }

    /// The status button's title. `colorByState` false ignores run states.
    static func attributedTitle(_ runs: [ReadoutRun], colorByState: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in runs {
            var attributes: [NSAttributedString.Key: Any] = [.font: font]
            if colorByState, let color = color(for: run.state) { attributes[.foregroundColor] = color }
            result.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return result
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
