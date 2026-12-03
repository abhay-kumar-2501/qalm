import CoreGraphics
import Foundation

/// Sample wallpapers drawn in code (no image files), PRD 10.3. Gradients are drawn one solid row
/// at a time (no dithering) and the busy stripes are column-constant blocks, so PNGs stay small.
public enum Backdrop: String, CaseIterable, Sendable {
    /// Blue to rose, top to bottom: the default for every surface render.
    case dusk
    /// Bright sky: the worst case for light text on clear glass.
    case noon
    /// High-contrast stripes and blocky noise: the worst case for legibility over glass.
    case busy
    /// Plain grey: component kit sheets.
    case flat

    /// The backdrop as an opaque sRGB image of `pixels` size.
    public func image(pixels: CGSize) -> CGImage {
        let w = max(1, Int(pixels.width)), h = max(1, Int(pixels.height))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .none
        ctx.setShouldAntialias(false)
        switch self {
        case .dusk:
            rows(ctx, w: w, h: h, stops: [(0, (0.17, 0.24, 0.50)), (0.55, (0.47, 0.38, 0.62)), (1, (0.86, 0.52, 0.56))])
        case .noon:
            rows(ctx, w: w, h: h, stops: [(0, (0.30, 0.58, 0.93)), (0.7, (0.66, 0.84, 0.98)), (1, (0.93, 0.96, 0.99))])
        case .flat:
            ctx.setFillColor(CGColor(srgbRed: 0.52, green: 0.53, blue: 0.55, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        case .busy:
            busy(ctx, w: w, h: h)
        }
        return ctx.makeImage()!
    }

    private typealias RGB = (Double, Double, Double)

    /// A vertical gradient, top to bottom, as solid rows. CGContext's origin is bottom-left.
    private func rows(_ ctx: CGContext, w: Int, h: Int, stops: [(Double, RGB)]) {
        for y in 0..<h {
            let t = Double(y) / Double(max(h - 1, 1))      // 0 at the top
            var lo = stops[0], hi = stops[stops.count - 1]
            for i in 0..<(stops.count - 1) where t >= stops[i].0 && t <= stops[i + 1].0 {
                lo = stops[i]; hi = stops[i + 1]
            }
            let f = hi.0 == lo.0 ? 0 : (t - lo.0) / (hi.0 - lo.0)
            let c = (lo.1.0 + (hi.1.0 - lo.1.0) * f, lo.1.1 + (hi.1.1 - lo.1.1) * f, lo.1.2 + (hi.1.2 - lo.1.2) * f)
            // Quantise to 8 bits so neighbouring rows repeat exactly.
            ctx.setFillColor(CGColor(srgbRed: (c.0 * 255).rounded() / 255, green: (c.1 * 255).rounded() / 255,
                                     blue: (c.2 * 255).rounded() / 255, alpha: 1))
            ctx.fill(CGRect(x: 0, y: h - 1 - y, width: w, height: 1))
        }
    }

    /// Vertical stripes in four high-contrast colours, broken by deterministic 24 px noise blocks.
    private func busy(_ ctx: CGContext, w: Int, h: Int) {
        let palette: [CGColor] = [
            CGColor(srgbRed: 0.05, green: 0.05, blue: 0.07, alpha: 1), CGColor(srgbRed: 0.97, green: 0.97, blue: 0.95, alpha: 1),
            CGColor(srgbRed: 0.98, green: 0.55, blue: 0.10, alpha: 1), CGColor(srgbRed: 0.10, green: 0.45, blue: 0.85, alpha: 1),
        ]
        let stripe = max(8, w / 40)
        for (i, x) in stride(from: 0, to: w, by: stripe).enumerated() {
            ctx.setFillColor(palette[i % palette.count])
            ctx.fill(CGRect(x: x, y: 0, width: stripe, height: h))
        }
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> UInt64 { seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return seed >> 33 }
        let block = 24
        for by in stride(from: 0, to: h, by: block) {
            for bx in stride(from: 0, to: w, by: block) where next() % 5 == 0 {
                ctx.setFillColor(palette[Int(next() % UInt64(palette.count))])
                ctx.fill(CGRect(x: bx, y: by, width: block, height: block))
            }
        }
    }
}
