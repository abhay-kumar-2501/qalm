import Foundation

/// An sRGB colour, components 0…1.
struct RGBAColor: Equatable, Sendable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1

    var hasAlpha: Bool { a < 0.999 }
}

/// The ways a colour can be copied from the colour preview (design spec 6.2).
enum ColorFormat: String, CaseIterable, Identifiable, Sendable {
    case hex, rgb, hsl, swiftUI, p3

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hex: "Hex"
        case .rgb: "RGB"
        case .hsl: "HSL"
        case .swiftUI: "SwiftUI"
        case .p3: "Display P3"
        }
    }

    func string(for color: RGBAColor) -> String {
        switch self {
        case .hex: ColorParsing.hexString(color)
        case .rgb: ColorParsing.rgbString(color)
        case .hsl: ColorParsing.hslString(color)
        case .swiftUI: ColorParsing.swiftUIString(color)
        case .p3: ColorParsing.p3String(color)
        }
    }
}

/// Colour strings in, colour strings out, and WCAG contrast. Pure and in-house: QalmClipboard
/// cannot import QalmCapture's colour tools.
enum ColorParsing {
    static let maxLength = 64

    // MARK: Parsing

    /// `#RGB`, `#RRGGBB`, `#RRGGBBAA`, `rgb()`/`rgba()`, `hsl()`/`hsla()` (comma or space syntax,
    /// `/ alpha`, percentages) and SwiftUI `Color(red:green:blue:[opacity:])`. Nil otherwise.
    static func parse(_ input: String) -> RGBAColor? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maxLength else { return nil }
        if text.hasPrefix("#") { return parseHex(text) }
        let lower = text.lowercased()
        if lower.hasPrefix("rgb") { return parseFunction(lower, names: ["rgba", "rgb"]).flatMap(rgb) }
        if lower.hasPrefix("hsl") { return parseFunction(lower, names: ["hsla", "hsl"]).flatMap(hsl) }
        if text.hasPrefix("Color(") || text.hasPrefix("UIColor(") || text.hasPrefix("NSColor(") {
            return parseSwiftUI(text)
        }
        return nil
    }

    static func parseHex(_ text: String) -> RGBAColor? {
        guard text.hasPrefix("#") else { return nil }
        var hex = String(text.dropFirst())
        guard [3, 6, 8].contains(hex.count), hex.allSatisfy(\.isHexDigit) else { return nil }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard let value = UInt64(hex, radix: 16) else { return nil }
        let v = hex.count == 6 ? (value << 8) | 0xFF : value
        return RGBAColor(r: Double((v >> 24) & 0xFF) / 255, g: Double((v >> 16) & 0xFF) / 255,
                         b: Double((v >> 8) & 0xFF) / 255, a: Double(v & 0xFF) / 255)
    }

    /// One argument of a CSS colour function: its number and whether it ended in `%`.
    private struct Arg { var value: Double; var percent: Bool; var unit: String }

    /// `name(args)` → arguments, split on commas, spaces and `/`.
    private static func parseFunction(_ text: String, names: [String]) -> [Arg]? {
        guard let name = names.first(where: { text.hasPrefix($0 + "(") }), text.hasSuffix(")") else { return nil }
        let inner = text.dropFirst(name.count + 1).dropLast()
        let parts = inner.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" || $0 == "\t" })
        var args: [Arg] = []
        for part in parts {
            var s = String(part)
            var percent = false
            var unit = ""
            if s.hasSuffix("%") { percent = true; s.removeLast() }
            for suffix in ["deg", "turn"] where s.hasSuffix(suffix) {
                unit = suffix
                s.removeLast(suffix.count)
            }
            guard let value = Double(s), value.isFinite else { return nil }
            args.append(Arg(value: value, percent: percent, unit: unit))
        }
        return (3...4).contains(args.count) ? args : nil
    }

    private static func alpha(_ args: [Arg]) -> Double? {
        guard args.count == 4 else { return 1 }
        let a = args[3].percent ? args[3].value / 100 : args[3].value
        return (0...1).contains(a) ? a : nil
    }

    private static func rgb(_ args: [Arg]) -> RGBAColor? {
        var channels: [Double] = []
        for arg in args.prefix(3) {
            guard arg.unit.isEmpty else { return nil }
            let v = arg.percent ? arg.value / 100 : arg.value / 255
            guard (0...1).contains(v) else { return nil }
            channels.append(v)
        }
        guard let a = alpha(args) else { return nil }
        return RGBAColor(r: channels[0], g: channels[1], b: channels[2], a: a)
    }

    private static func hsl(_ args: [Arg]) -> RGBAColor? {
        var h = args[0].value
        if args[0].unit == "turn" { h *= 360 }
        guard !args[0].percent else { return nil }
        let s = args[1].value / 100, l = args[2].value / 100
        guard args[1].percent || args[1].value <= 100, args[2].percent || args[2].value <= 100,
              (0...1).contains(s), (0...1).contains(l), let a = alpha(args) else { return nil }
        var color = fromHSL(h: h, s: s, l: l)
        color.a = a
        return color
    }

    /// `Color(red: 0.2, green: 0.4, blue: 0.6, opacity: 0.5)`, optionally with `.sRGB, ` first.
    private static func parseSwiftUI(_ text: String) -> RGBAColor? {
        guard let open = text.firstIndex(of: "("), text.hasSuffix(")") else { return nil }
        let inner = text[text.index(after: open)..<text.index(before: text.endIndex)]
        var values: [String: Double] = [:]
        for part in inner.split(separator: ",") {
            let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 1, pair[0] == ".sRGB" || pair[0] == ".displayP3" { continue }
            guard pair.count == 2, let v = Double(pair[1]), (0...1).contains(v) else { return nil }
            values[pair[0]] = v
        }
        guard let r = values["red"], let g = values["green"], let b = values["blue"] else { return nil }
        let allowed: Set<String> = ["red", "green", "blue", "opacity", "alpha"]
        guard Set(values.keys).isSubset(of: allowed) else { return nil }
        return RGBAColor(r: r, g: g, b: b, a: values["opacity"] ?? values["alpha"] ?? 1)
    }

    // MARK: Conversions

    static func fromHSL(h: Double, s: Double, l: Double) -> RGBAColor {
        let hue = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
        guard s > 0 else { return RGBAColor(r: l, g: l, b: l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func channel(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return RGBAColor(r: channel(hue + 1.0 / 3), g: channel(hue), b: channel(hue - 1.0 / 3))
    }

    /// Hue in degrees 0..<360, saturation and lightness 0…1.
    static func toHSL(_ c: RGBAColor) -> (h: Double, s: Double, l: Double) {
        let maxV = max(c.r, c.g, c.b), minV = min(c.r, c.g, c.b)
        let l = (maxV + minV) / 2
        let d = maxV - minV
        guard d > 1e-9 else { return (0, 0, l) }
        let s = l > 0.5 ? d / (2 - maxV - minV) : d / (maxV + minV)
        var h: Double
        if maxV == c.r { h = (c.g - c.b) / d + (c.g < c.b ? 6 : 0) }
        else if maxV == c.g { h = (c.b - c.r) / d + 2 }
        else { h = (c.r - c.g) / d + 4 }
        h *= 60
        return (h, s, l)
    }

    private static func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }

    static func hexString(_ c: RGBAColor) -> String {
        var s = String(format: "#%02X%02X%02X", byte(c.r), byte(c.g), byte(c.b))
        if c.hasAlpha { s += String(format: "%02X", byte(c.a)) }
        return s
    }

    static func rgbString(_ c: RGBAColor) -> String {
        c.hasAlpha ? "rgba(\(byte(c.r)), \(byte(c.g)), \(byte(c.b)), \(trim(c.a, 2)))"
            : "rgb(\(byte(c.r)), \(byte(c.g)), \(byte(c.b)))"
    }

    static func hslString(_ c: RGBAColor) -> String {
        let (h, s, l) = toHSL(c)
        let body = "\(Int(h.rounded()) % 360), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%"
        return c.hasAlpha ? "hsla(\(body), \(trim(c.a, 2)))" : "hsl(\(body))"
    }

    static func swiftUIString(_ c: RGBAColor) -> String {
        var s = "Color(red: \(trim(c.r, 3)), green: \(trim(c.g, 3)), blue: \(trim(c.b, 3))"
        if c.hasAlpha { s += ", opacity: \(trim(c.a, 2))" }
        return s + ")"
    }

    /// The same colour in Display P3 (CSS `color(display-p3 …)`).
    static func p3String(_ c: RGBAColor) -> String {
        let p = toDisplayP3(c)
        var s = "color(display-p3 \(fixed(p.r)) \(fixed(p.g)) \(fixed(p.b))"
        if c.hasAlpha { s += " / \(trim(c.a, 2))" }
        return s + ")"
    }

    /// sRGB → linear → Display P3 (same white point and transfer curve).
    static func toDisplayP3(_ c: RGBAColor) -> RGBAColor {
        let r = linear(c.r), g = linear(c.g), b = linear(c.b)
        let pr = 0.822_462_1 * r + 0.177_538_0 * g + 0.000_000_0 * b
        let pg = 0.033_194_2 * r + 0.966_805_8 * g + 0.000_000_0 * b
        let pb = 0.017_082_7 * r + 0.072_397_4 * g + 0.910_519_9 * b
        return RGBAColor(r: gamma(pr), g: gamma(pg), b: gamma(pb), a: c.a)
    }

    private static func linear(_ v: Double) -> Double {
        v <= 0.040_45 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private static func gamma(_ v: Double) -> Double {
        let x = min(max(v, 0), 1)
        return x <= 0.003_130_8 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
    }

    /// Up to `digits` decimals, trailing zeros dropped ("0.5", "1", "0.333").
    static func trim(_ v: Double, _ digits: Int) -> String {
        var s = String(format: "%.\(digits)f", v)
        while s.contains("."), s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    private static func fixed(_ v: Double) -> String { String(format: "%.3f", v) }

    // MARK: Contrast (WCAG 2.x)

    static func relativeLuminance(_ c: RGBAColor) -> Double {
        0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    /// `c` composited over an opaque background.
    static func composite(_ c: RGBAColor, over bg: RGBAColor) -> RGBAColor {
        RGBAColor(r: c.r * c.a + bg.r * (1 - c.a), g: c.g * c.a + bg.g * (1 - c.a), b: c.b * c.a + bg.b * (1 - c.a))
    }

    /// 1…21. A translucent foreground is composited over the background first.
    static func contrastRatio(_ fg: RGBAColor, _ bg: RGBAColor) -> Double {
        let solid = composite(fg, over: bg)
        let a = relativeLuminance(solid), b = relativeLuminance(bg)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    enum Grade: String, Sendable {
        case aaa = "AAA", aa = "AA", aaLarge = "AA Large", fail = "Fail"
    }

    /// Normal-size text grade: AAA ≥ 7, AA ≥ 4.5, AA Large ≥ 3.
    static func grade(_ ratio: Double) -> Grade {
        if ratio >= 7 { return .aaa }
        if ratio >= 4.5 { return .aa }
        if ratio >= 3 { return .aaLarge }
        return .fail
    }

    static let white = RGBAColor(r: 1, g: 1, b: 1)
    static let black = RGBAColor(r: 0, g: 0, b: 0)

    /// "4.6:1".
    static func ratioText(_ ratio: Double) -> String { "\(trim((ratio * 10).rounded() / 10, 1)):1" }
}
