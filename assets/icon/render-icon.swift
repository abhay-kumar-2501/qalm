// Renders the qalm app icon (docs/BRAND.md section 7) with CoreGraphics at an exact pixel size.
//   swiftc -O assets/icon/render-icon.swift -o render-icon
//   render-icon full|small <pixels> <out.png>
// Geometry matches assets/brand/app-icon.svg and app-icon-small.svg (1024 canvas, y down).
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count == 4, args[1] == "full" || args[1] == "small", let px = Int(args[2]), px > 0 else {
    FileHandle.standardError.write(Data("usage: render-icon full|small <pixels> <out.png>\n".utf8))
    exit(2)
}
let small = args[1] == "small"
let cs = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255, a])!
}

guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
ctx.interpolationQuality = .high
ctx.setShouldAntialias(true)
// Flip to SVG orientation (origin top-left) and scale the 1024 canvas to the target size.
let k = CGFloat(px) / 1024
ctx.translateBy(x: 0, y: CGFloat(px))
ctx.scaleBy(x: k, y: -k)

let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
let body = CGPath(roundedRect: rect, cornerWidth: 186, cornerHeight: 186, transform: nil)
let mist: UInt32 = 0xF4F8F6

ctx.saveGState()
ctx.addPath(body)
ctx.clip()
let water = CGGradient(colorsSpace: cs, colors: [rgb(0x7BB0A4), rgb(0x417469)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(water, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
if !small {
    let light = CGGradient(colorsSpace: cs, colors: [rgb(0xFFFFFF, 0.24), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    let c = CGPoint(x: rect.minX + 0.5 * rect.width, y: rect.minY + 0.22 * rect.height)
    ctx.drawRadialGradient(light, startCenter: c, startRadius: 0, endCenter: c, endRadius: 0.8 * rect.width, options: [])
}
ctx.restoreGState()

func ring(_ r: CGFloat, _ w: CGFloat, _ a: CGFloat) {
    ctx.setStrokeColor(rgb(mist, a))
    ctx.setLineWidth(w)
    ctx.strokeEllipse(in: CGRect(x: 512 - r, y: 512 - r, width: 2 * r, height: 2 * r))
}
func drop(_ r: CGFloat) {
    ctx.setFillColor(rgb(mist))
    ctx.fillEllipse(in: CGRect(x: 512 - r, y: 512 - r, width: 2 * r, height: 2 * r))
}
if small {
    ring(232, 72, 1); drop(84)
} else {
    ring(336, 14, 0.22); ring(244, 22, 0.5); ring(140, 32, 1); drop(50)
}

guard let img = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[3]) as CFURL, UTType.png.identifier as CFString, 1, nil)
else { exit(1) }
CGImageDestinationAddImage(dest, img, nil)
guard CGImageDestinationFinalize(dest) else { exit(1) }
