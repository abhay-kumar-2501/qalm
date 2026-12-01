import AppKit
import Foundation
import QalmCore

// The colour picker (spec 10.5): `NSColorSampler` is the system loupe, public and needing no
// permission. These are the formats it copies.

/// An sRGB colour, components 0...1.
public struct RGBColor: Sendable, Equatable, Codable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = Self.clamp(red)
        self.green = Self.clamp(green)
        self.blue = Self.clamp(blue)
    }

    private static func clamp(_ v: Double) -> Double { min(1, max(0, v)) }

    /// From a `#RRGGBB` or `RRGGBB` string.
    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }

    public init(_ color: NSColor) {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        self.init(red: Double(srgb.redComponent), green: Double(srgb.greenComponent), blue: Double(srgb.blueComponent))
    }

    var bytes: (r: Int, g: Int, b: Int) {
        (Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    /// Hue 0..<360, saturation and lightness 0...1.
    public var hsl: (h: Double, s: Double, l: Double) {
        let maxC = max(red, green, blue), minC = min(red, green, blue)
        let l = (maxC + minC) / 2
        let delta = maxC - minC
        guard delta > 1e-12 else { return (0, 0, l) }
        let s = delta / (1 - abs(2 * l - 1))
        var h: Double
        switch maxC {
        case red: h = ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
        case green: h = (blue - red) / delta + 2
        default: h = (red - green) / delta + 4
        }
        h *= 60
        if h < 0 { h += 360 }
        return (h, s, l)
    }

    /// The same colour in Display P3 components.
    public var displayP3: (r: Double, g: Double, b: Double) {
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB), let p3 = CGColorSpace(name: CGColorSpace.displayP3),
              let source = CGColor(colorSpace: srgb, components: [CGFloat(red), CGFloat(green), CGFloat(blue), 1]),
              let converted = source.converted(to: p3, intent: .defaultIntent, options: nil),
              let c = converted.components, c.count >= 3 else { return (red, green, blue) }
        return (min(1, max(0, Double(c[0]))), min(1, max(0, Double(c[1]))), min(1, max(0, Double(c[2]))))
    }

    /// WCAG 2 relative luminance, 0 (black) ... 1 (white).
    public var relativeLuminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    public static let white = RGBColor(red: 1, green: 1, blue: 1)
    public static let black = RGBColor(red: 0, green: 0, blue: 0)
}

/// WCAG 2 contrast between two colours (design spec 7.3: "4.6 : 1 AA").
public enum ColorContrast {
    public enum Grade: String, Sendable, Equatable {
        case aaa = "AAA", aa = "AA", aaLarge = "AA Large", fail = "Fail"
    }

    /// (L1 + 0.05) / (L2 + 0.05) with L1 the lighter: 1 ... 21.
    public static func ratio(_ a: RGBColor, _ b: RGBColor) -> Double {
        let la = a.relativeLuminance, lb = b.relativeLuminance
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// For normal text: AAA from 7, AA from 4.5, AA Large from 3.
    public static func grade(_ ratio: Double) -> Grade {
        // Judge the ratio as shown (one decimal) so the label never contradicts the number.
        let shown = (ratio * 10).rounded() / 10
        if shown >= 7 { return .aaa }
        if shown >= 4.5 { return .aa }
        if shown >= 3 { return .aaLarge }
        return .fail
    }

    /// `4.6 : 1 AA`.
    public static func label(_ ratio: Double) -> String {
        String(format: "%.1f : 1 ", ratio) + grade(ratio).rawValue
    }
}

public enum ColorFormat: String, Sendable, CaseIterable, Codable {
    case hex, rgb, hsl, swiftUI, displayP3

    /// Short name for the colour card rows.
    public var shortTitle: String {
        switch self {
        case .hex: return "Hex"
        case .rgb: return "RGB"
        case .hsl: return "HSL"
        case .swiftUI: return "SwiftUI"
        case .displayP3: return "Display P3"
        }
    }

    public var title: String {
        switch self {
        case .hex: return "Hex (#RRGGBB)"
        case .rgb: return "rgb()"
        case .hsl: return "HSL"
        case .swiftUI: return "SwiftUI Color"
        case .displayP3: return "Display P3"
        }
    }

    /// The text this format copies.
    public func string(for color: RGBColor) -> String {
        let b = color.bytes
        switch self {
        case .hex:
            return String(format: "#%02X%02X%02X", b.r, b.g, b.b)
        case .rgb:
            return "rgb(\(b.r), \(b.g), \(b.b))"
        case .hsl:
            let hsl = color.hsl
            return "hsl(\(Int(hsl.h.rounded()) % 360), \(Int((hsl.s * 100).rounded()))%, \(Int((hsl.l * 100).rounded()))%)"
        case .swiftUI:
            return String(format: "Color(red: %.3f, green: %.3f, blue: %.3f)", color.red, color.green, color.blue)
        case .displayP3:
            let p3 = color.displayP3
            return String(format: "Color(.displayP3, red: %.3f, green: %.3f, blue: %.3f)", p3.r, p3.g, p3.b)
        }
    }
}

/// The last 12 colours picked, newest first, kept in `settings.json` as hex strings.
public enum RecentColors {
    public static let limit = 12
    static let key = SettingKey<[String]>("capture.recentColors", default: [])

    /// `hex` first; an existing entry moves to the front instead of repeating.
    public static func adding(_ hex: String, to list: [String]) -> [String] {
        let normalized = hex.uppercased()
        var out = list.filter { $0.uppercased() != normalized }
        out.insert(normalized, at: 0)
        return Array(out.prefix(limit))
    }
}

/// Runs the system loupe. Wrapped so the feature can be tested without a screen.
@MainActor protocol ColorSampling: AnyObject {
    func pick(_ completion: @escaping @MainActor (NSColor?) -> Void)
}

@MainActor final class SystemColorSampler: ColorSampling {
    private var sampler: NSColorSampler?

    func pick(_ completion: @escaping @MainActor (NSColor?) -> Void) {
        let sampler = NSColorSampler()
        self.sampler = sampler
        sampler.show { color in
            MainActor.assumeIsolated {
                self.sampler = nil
                completion(color)
            }
        }
    }
}

/// Picks a colour, copies it in the chosen format and remembers it.
@MainActor final class ColorPickerService {
    private let context: AppContext
    private let sampler: any ColorSampling
    private let pasteboard: NSPasteboard

    init(context: AppContext, sampler: any ColorSampling = SystemColorSampler(), pasteboard: NSPasteboard = .general) {
        self.context = context
        self.sampler = sampler
        self.pasteboard = pasteboard
    }

    var recent: [String] { context.settings.get(RecentColors.key) }

    /// Called after a pick was copied, with the hex and the format copied: the colour card
    /// trigger (design spec 7.3). Not called for cancelled picks or `copy(hex:format:)`.
    var onPicked: (@MainActor (String, ColorFormat) -> Void)?

    /// Shows the loupe; on a click, copies the colour and reports the copied text.
    func pick(format: ColorFormat = .hex, completion: @escaping @MainActor (String?) -> Void = { _ in }) {
        sampler.pick { [weak self] color in
            guard let self, let color else { completion(nil); return }
            let rgb = RGBColor(color)
            let text = self.accept(rgb, format: format)
            completion(text)
            self.onPicked?(ColorFormat.hex.string(for: rgb), format)
        }
    }

    /// Copies a colour already in the recent list.
    @discardableResult
    func copy(hex: String, format: ColorFormat) -> String? {
        guard let color = RGBColor(hex: hex) else { return nil }
        return accept(color, format: format, remember: false)
    }

    private func accept(_ color: RGBColor, format: ColorFormat, remember: Bool = true) -> String {
        let text = format.string(for: color)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        context.pasteboardGuard.markOwnWrite(changeCount: pasteboard.changeCount)
        if remember {
            context.settings.set(RecentColors.key, RecentColors.adding(ColorFormat.hex.string(for: color), to: recent))
        }
        return text
    }
}
