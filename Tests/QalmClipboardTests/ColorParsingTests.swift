import Foundation
import Testing
@testable import QalmClipboard

struct ColorParsingTests {
    static func close(_ a: RGBAColor?, _ b: RGBAColor, tolerance: Double = 0.003) -> Bool {
        guard let a else { return false }
        return abs(a.r - b.r) < tolerance && abs(a.g - b.g) < tolerance && abs(a.b - b.b) < tolerance && abs(a.a - b.a) < tolerance
    }

    static let teal = RGBAColor(r: 85.0 / 255, g: 146.0 / 255, b: 134.0 / 255)

    @Test func everyInputFormatParsesToTheSameColour() {
        for input in ["#559286", "#559286FF", "rgb(85, 146, 134)", "rgb(85 146 134)", "rgba(85, 146, 134, 1)",
                      "RGB(85,146,134)", "hsl(168, 26.4%, 45.3%)", "Color(red: 0.3333, green: 0.5725, blue: 0.5255)"] {
            #expect(Self.close(ColorParsing.parse(input), Self.teal, tolerance: 0.006), "\(input)")
        }
    }

    @Test func shortHexAndAlpha() {
        #expect(ColorParsing.parse("#fff") == RGBAColor(r: 1, g: 1, b: 1))
        let translucent = ColorParsing.parse("#FF000080")
        #expect(Self.close(translucent, RGBAColor(r: 1, g: 0, b: 0, a: 128.0 / 255)))
        #expect(translucent?.hasAlpha == true)
        #expect(Self.close(ColorParsing.parse("rgba(255, 0, 0, 50%)"), RGBAColor(r: 1, g: 0, b: 0, a: 0.5)))
        #expect(Self.close(ColorParsing.parse("hsla(0 100% 50% / 0.25)"), RGBAColor(r: 1, g: 0, b: 0, a: 0.25)))
        #expect(Self.close(ColorParsing.parse("Color(red: 1, green: 0, blue: 0, opacity: 0.5)"), RGBAColor(r: 1, g: 0, b: 0, a: 0.5)))
    }

    @Test func malformedInputsAreRejected() {
        for input in ["#12345", "#1234567", "#xyz", "rgb(256, 0, 0)", "rgb(0,0)", "rgb(a, b, c)", "hsl(10%, 50%, 50%)",
                      "rgba(0, 0, 0, 2)", "Color(red: 0.5)", "Color(hue: 0.5, saturation: 1, brightness: 1)", "",
                      "#559286 is teal"] {
            #expect(ColorParsing.parse(input) == nil, "\(input)")
        }
    }

    @Test func outputFormats() {
        let c = Self.teal
        #expect(ColorFormat.hex.string(for: c) == "#559286")
        #expect(ColorFormat.rgb.string(for: c) == "rgb(85, 146, 134)")
        #expect(ColorFormat.hsl.string(for: c) == "hsl(168, 26%, 45%)")
        #expect(ColorFormat.swiftUI.string(for: c) == "Color(red: 0.333, green: 0.573, blue: 0.525)")
        #expect(ColorFormat.p3.string(for: c).hasPrefix("color(display-p3 "))
        var half = c
        half.a = 0.5
        #expect(ColorFormat.hex.string(for: half) == "#55928680")
        #expect(ColorFormat.rgb.string(for: half) == "rgba(85, 146, 134, 0.5)")
        #expect(ColorFormat.swiftUI.string(for: half).hasSuffix(", opacity: 0.5)"))
    }

    @Test func hslRoundTrip() {
        for hex in ["#559286", "#FF0000", "#00FF00", "#0000FF", "#808080", "#123456", "#FEDCBA"] {
            let c = ColorParsing.parse(hex)!
            let hsl = ColorParsing.toHSL(c)
            #expect(Self.close(ColorParsing.fromHSL(h: hsl.h, s: hsl.s, l: hsl.l), c), "\(hex)")
        }
    }

    @Test func displayP3OfPrimaries() {
        // sRGB white stays white; sRGB red sits inside P3 (red < 1, green > 0).
        #expect(Self.close(ColorParsing.toDisplayP3(RGBAColor(r: 1, g: 1, b: 1)), RGBAColor(r: 1, g: 1, b: 1)))
        let red = ColorParsing.toDisplayP3(RGBAColor(r: 1, g: 0, b: 0))
        #expect(abs(red.r - 0.9175) < 0.002 && abs(red.g - 0.2003) < 0.002 && abs(red.b - 0.1386) < 0.002)
    }

    @Test func wcagContrast() {
        #expect(abs(ColorParsing.contrastRatio(ColorParsing.black, ColorParsing.white) - 21) < 0.001)
        #expect(abs(ColorParsing.contrastRatio(ColorParsing.white, ColorParsing.white) - 1) < 0.001)
        // #767676 is the classic 4.54:1 grey on white.
        let grey = ColorParsing.parse("#767676")!
        let ratio = ColorParsing.contrastRatio(grey, ColorParsing.white)
        #expect(abs(ratio - 4.54) < 0.01)
        #expect(ColorParsing.grade(ratio) == .aa)
        #expect(ColorParsing.ratioText(ratio) == "4.5:1")
        #expect(ColorParsing.grade(7.0) == .aaa)
        #expect(ColorParsing.grade(3.2) == .aaLarge)
        #expect(ColorParsing.grade(2.9) == .fail)
        // Symmetric.
        #expect(abs(ColorParsing.contrastRatio(ColorParsing.white, grey) - ratio) < 0.0001)
    }

    @Test func translucentColourIsCompositedBeforeContrast() {
        let halfBlack = RGBAColor(r: 0, g: 0, b: 0, a: 0.5)
        let onWhite = ColorParsing.contrastRatio(halfBlack, ColorParsing.white)
        let mid = ColorParsing.contrastRatio(RGBAColor(r: 0.5, g: 0.5, b: 0.5), ColorParsing.white)
        #expect(abs(onWhite - mid) < 0.001)
        #expect(abs(ColorParsing.contrastRatio(halfBlack, ColorParsing.black) - 1) < 0.001)
    }
}
