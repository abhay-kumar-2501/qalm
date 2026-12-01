import AppKit
import QalmCore

/// Draws a row of readout cells into one `NSImage` for the status button (telemetry spec 8.2).
///
/// When every cell is normal the image is a template: the menu bar tints it for light, dark and
/// wallpaper-tinted bars. When any cell is at caution or warning the image is not a template:
/// normal ink is `labelColor` resolved in the given appearance, the alerting cell is drawn in
/// `systemOrange` or `systemRed` and gains `exclamationmark.triangle.fill`, so state is never
/// colour alone. Colours are resolved when the image is made, so the controller remakes it when
/// the button's `effectiveAppearance` changes.
enum ReadoutImage {
    typealias Layout = ReadoutCellLayout

    /// Colours resolved for one appearance, as plain components so the drawing handler captures
    /// only values.
    struct Palette: Equatable, Sendable {
        struct RGBA: Equatable, Sendable {
            var r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat
            var color: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
            init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) { self.r = r; self.g = g; self.b = b; self.a = a }
            init(_ color: NSColor) {
                let c = color.usingColorSpace(.sRGB) ?? NSColor.black
                self.init(r: c.redComponent, g: c.greenComponent, b: c.blueComponent, a: c.alphaComponent)
            }
        }
        var ink: RGBA
        var caution: RGBA
        var warning: RGBA

        /// Template drawing: black ink (only alpha matters).
        static let template = Palette(ink: RGBA(r: 0, g: 0, b: 0, a: 1), caution: RGBA(r: 0, g: 0, b: 0, a: 1),
                                      warning: RGBA(r: 0, g: 0, b: 0, a: 1))

        /// `labelColor`, `systemOrange` and `systemRed` resolved in `appearance`.
        static func resolved(in appearance: NSAppearance) -> Palette {
            var palette = template
            appearance.performAsCurrentDrawingAppearance {
                palette = Palette(ink: RGBA(NSColor.labelColor), caution: RGBA(NSColor.systemOrange),
                                  warning: RGBA(NSColor.systemRed))
            }
            return palette
        }

        func color(for state: MetricState) -> NSColor {
            switch state {
            case .normal: ink.color
            case .caution: caution.color
            case .warning: warning.color
            }
        }
    }

    /// True when no cell is alerting (the image can be tinted by the menu bar).
    static func isTemplate(_ cells: [ReadoutCellSpec]) -> Bool {
        cells.allSatisfy { !$0.isAlerting }
    }

    static func size(for cells: [ReadoutCellSpec]) -> NSSize {
        NSSize(width: Layout.width(of: cells), height: Layout.barHeight)
    }

    /// The image for `cells`; `appearance` resolves the colours of a non-template image.
    static func image(_ cells: [ReadoutCellSpec], appearance: NSAppearance) -> NSImage {
        let template = isTemplate(cells)
        let palette = template ? Palette.template : Palette.resolved(in: appearance)
        let image = NSImage(size: size(for: cells), flipped: false) { _ in
            draw(cells, palette: palette)
            return true
        }
        image.isTemplate = template
        return image
    }

    // MARK: Drawing (unflipped: y grows upwards)

    static func draw(_ cells: [ReadoutCellSpec], palette: Palette) {
        var x = Layout.outerPadding
        for cell in cells {
            drawCell(cell, at: x, palette: palette)
            x += cell.width + Layout.cellGap
        }
    }

    private static func drawCell(_ cell: ReadoutCellSpec, at originX: CGFloat, palette: Palette) {
        let ink = palette.color(for: cell.state)
        let midY = Layout.barHeight / 2
        var x = originX
        if cell.isAlerting {
            drawSymbol(ReadoutSymbols.alert, color: ink, x: x)
            x += Layout.markWidth + Layout.markGap
        }
        switch cell.kind {
        case .value:
            switch cell.mark {
            case .none: break
            case .symbol(let name):
                drawSymbol(name, color: ink, x: x)
                x += Layout.markWidth + Layout.markGap
            case .label(let text):
                let width = Layout.measure(text, font: Layout.labelFont)
                drawText(text, font: Layout.labelFont, color: ink, x: x, width: width, centerY: midY)
                x += width + Layout.markGap
            }
            drawText(cell.text, font: Layout.valueFont, color: ink, x: x, width: cell.textWidth, centerY: midY)

        case .ring(let step):
            let side = Layout.ringSize
            let lineWidth: CGFloat = 2
            let center = NSPoint(x: x + side / 2, y: midY)
            let radius = (side - lineWidth) / 2
            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            track.lineWidth = lineWidth
            ink.withAlphaComponent(0.3).setStroke()
            track.stroke()
            if let step, step > 0 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: center, radius: radius, startAngle: 90,
                              endAngle: 90 - 360 * CGFloat(step) / CGFloat(Layout.ringSteps), clockwise: true)
                arc.lineWidth = lineWidth
                arc.lineCapStyle = .round
                ink.setStroke()
                arc.stroke()
            }
            x += side + Layout.markGap
            drawText(cell.text, font: Layout.valueFont, color: ink, x: x, width: cell.textWidth, centerY: midY)

        case .bar(let step):
            let size = Layout.barSize
            let rect = NSRect(x: x, y: midY - size.height / 2, width: size.width, height: size.height)
            let capsule = NSBezierPath(roundedRect: rect, xRadius: size.width / 2, yRadius: size.width / 2)
            ink.withAlphaComponent(0.3).setFill()
            capsule.fill()
            if let step, step > 0 {
                NSGraphicsContext.saveGraphicsState()
                capsule.addClip()
                ink.setFill()
                NSRect(x: rect.minX, y: rect.minY, width: rect.width,
                       height: rect.height * CGFloat(step) / CGFloat(Layout.barSteps)).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            x += size.width + Layout.markGap
            drawText(cell.text, font: Layout.valueFont, color: ink, x: x, width: cell.textWidth, centerY: midY)

        case .trend(let points):
            let size = Layout.trendSize
            let minY = midY - size.height / 2
            ink.withAlphaComponent(0.3).setFill()
            NSRect(x: x, y: minY, width: size.width, height: 0.5).fill()
            let line = NSBezierPath()
            line.lineWidth = 1
            line.lineJoinStyle = .round
            line.lineCapStyle = .round
            var lastIndex: Int?
            var last: NSPoint?
            for (index, level) in points.enumerated() where level >= 0 {
                let point = NSPoint(x: x + CGFloat(index) + 0.5,
                                    y: minY + 0.5 + CGFloat(level) / CGFloat(Layout.trendLevels) * (size.height - 1))
                // Columns are narrower than an ambient sample period: bridge short empty runs,
                // break the line only at a real gap.
                if let lastIndex, index - lastIndex <= Layout.trendBridge { line.line(to: point) } else { line.move(to: point) }
                lastIndex = index
                last = point
            }
            ink.setStroke()
            line.stroke()
            if let last {
                ink.setFill()
                NSBezierPath(ovalIn: NSRect(x: last.x - 1, y: last.y - 1, width: 2, height: 2)).fill()
            }
            x += size.width + Layout.markGap
            drawText(cell.text, font: Layout.valueFont, color: ink, x: x, width: cell.textWidth, centerY: midY)

        case .cores(let levels, let clusterBreak):
            let bar = Layout.coreBar
            let minY = midY - bar.height / 2
            for (index, level) in levels.enumerated() {
                if index == clusterBreak { x += 2 }
                ink.withAlphaComponent(0.3).setFill()
                NSRect(x: x, y: minY, width: bar.width, height: bar.height).fill()
                if level > 0 {
                    ink.setFill()
                    NSRect(x: x, y: minY, width: bar.width,
                           height: bar.height * CGFloat(level) / CGFloat(Layout.coreLevels)).fill()
                }
                x += bar.width + 1
            }

        case .pair(let second):
            let lines = Layout.pairLineHeight
            drawText(cell.text, font: Layout.pairFont, color: ink, x: x, width: cell.textWidth, centerY: midY + lines / 2)
            drawText(second, font: Layout.pairFont, color: ink, x: x, width: cell.textWidth, centerY: midY - lines / 2)
        }
    }

    /// Text right-aligned in its slot, centred vertically on `centerY`.
    private static func drawText(_ text: String, font: NSFont, color: NSColor, x: CGFloat, width: CGFloat, centerY: CGFloat) {
        guard !text.isEmpty else { return }
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let size = string.size()
        string.draw(at: NSPoint(x: x + max(0, width - size.width), y: (centerY - size.height / 2).rounded()))
    }

    /// A symbol at 11 pt medium, fitted into the 12 × 16 mark box.
    private static func drawSymbol(_ name: String, color: NSColor, x: CGFloat) {
        guard let image = ReadoutSymbols.image(name, color: color) else { return }
        let box = NSRect(x: x, y: (Layout.barHeight - Layout.contentHeight) / 2, width: Layout.markWidth, height: Layout.contentHeight)
        let scale = min(1, box.width / max(image.size.width, 1), box.height / max(image.size.height, 1))
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
        image.draw(in: rect)
    }
}
