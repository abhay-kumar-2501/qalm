import CoreGraphics
import CoreImage
import SwiftUI

/// Simulated clear glass for offscreen renders (PRD 10.3). Real Liquid Glass cannot be captured
/// offscreen, so this draws: the backdrop cropped to the shape and blurred once (Core Image
/// Gaussian, radius 30 pt), saturation +20%, a 1 pt inner highlight (white 30% at the top fading to
/// 0) and a 0.5 pt outer edge (black 12%). Everything token-governed (scrims, plates, controls) is
/// drawn by the real views on top; only the clear glass itself is approximate.
///
/// The P1 token seam (`\.qGlassRenderer`, PRD 3.10) is not in `QalmCore` yet; once it is, the
/// renderer conforms by drawing `SimulatedGlass` for the shape it is given. Until then
/// `Render.png` draws it behind the view for `RenderFrame.glass` and `.todayGlass`.
public enum SimulatedGlass {
    public static let blurRadius: CGFloat = 30
    public static let saturation: CGFloat = 1.2

    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// The blurred, saturated backdrop for a whole canvas; crop it to a shape with `GlassShape`.
    /// `scale` is pixels per point of `backdrop`.
    public static func blurred(_ backdrop: CGImage, scale: CGFloat) -> CGImage {
        let input = CIImage(cgImage: backdrop)
        let extent = input.extent
        let blur = input.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: blurRadius * scale])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation])
            .cropped(to: extent)
        return context.createCGImage(blur, from: extent, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) ?? backdrop
    }
}

/// The glass layer for one shape: the blurred canvas, positioned so that the part under the
/// shape lines up with the backdrop behind it, plus the highlight and edge. `origin` is the
/// shape's top-left in canvas points; `canvas` is the canvas size in points.
public struct GlassShape<S: InsettableShape>: View {
    let blurred: CGImage
    let canvas: CGSize
    let origin: CGPoint
    let shape: S
    /// Extra tint over the glass (0 = clear). Today's `.regular` glass is tinted; Lumen bands are clear.
    var tint: Color = .clear

    public init(blurred: CGImage, canvas: CGSize, origin: CGPoint, shape: S, tint: Color = .clear) {
        self.blurred = blurred
        self.canvas = canvas
        self.origin = origin
        self.shape = shape
        self.tint = tint
    }

    public var body: some View {
        GeometryReader { proxy in
            Image(decorative: blurred, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: canvas.width, height: canvas.height)
                .offset(x: -origin.x, y: -origin.y)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .overlay { tint }
                .clipShape(shape)
                .overlay {
                    shape.inset(by: 0.5).stroke(
                        LinearGradient(colors: [.white.opacity(0.30), .white.opacity(0)], startPoint: .top,
                                       endPoint: UnitPoint(x: 0.5, y: 0.35)),
                        lineWidth: 1)
                }
                .overlay { shape.inset(by: -0.25).stroke(Color.black.opacity(0.12), lineWidth: 0.5) }
        }
    }
}
