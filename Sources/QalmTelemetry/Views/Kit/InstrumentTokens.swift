import AppKit
import QalmCore
import SwiftUI

// Shared tokens of the instrument kit (design spec 2): motion, the single-hue intensity ramp,
// tile heights and the Increase Contrast rules. Nothing here defines a palette: colours resolve
// through SwiftUI and AppKit so light, dark, Increase Contrast and the accent colour all follow
// the system.

/// Motion tokens (spec 2.4). An animation only ever starts because a sample arrived or the user
/// acted; nothing loops. `resolved` returns nil when motion is not allowed.
enum Instrument {
    /// Pointer, arc, bar and flow-width changes when a sample lands.
    static let settle: Animation = .snappy(duration: 0.25)
    /// Page and mode switches (opacity).
    static let page: Animation = .easeOut(duration: 0.15)
    /// Flow chevrons advance one pitch per sample.
    static let flowStep: Animation = .linear(duration: 0.35)
    static let flowStepDuration: TimeInterval = 0.35

    /// The token, or nil under Reduce Motion or while the instruments are held still (covered,
    /// frozen, scrubbing).
    static func resolved(_ animation: Animation, reduceMotion: Bool, motion: InstrumentMotion) -> Animation? {
        reduceMotion || !motion.allowed ? nil : animation
    }
}

/// Whether instruments may animate right now. Set once by the root view from the sampler's
/// state; kit views read it from the environment.
struct InstrumentMotion: Equatable, Sendable {
    /// False while the window is covered, frozen or scrubbing.
    var allowed: Bool = true
    /// Low Power Mode: the flow chevrons stay off (spec 2.4).
    var lowPower: Bool = false

    var allowsFlow: Bool { allowed && !lowPower }
}

private struct InstrumentMotionKey: EnvironmentKey {
    static let defaultValue = InstrumentMotion()
}

extension EnvironmentValues {
    var instrumentMotion: InstrumentMotion {
        get { self[InstrumentMotionKey.self] }
        set { self[InstrumentMotionKey.self] = newValue }
    }
}

/// The single-hue intensity ramp of spec 2.2: `Color.accentColor` at opacity
/// `floor + (1 − floor) · f^0.8`, with floor 0.06 (0.18 under Increase Contrast). Monotonic in
/// lightness, so it survives greyscale and Differentiate Without Colour.
enum IntensityRamp {
    static let floor: Double = 0.06
    static let contrastFloor: Double = 0.18

    /// Opacity for a 0…1 intensity. Non-finite input is the floor.
    static func opacity(_ f: Double, increasedContrast: Bool = false) -> Double {
        let base = increasedContrast ? contrastFloor : floor
        let clamped = f.isFinite ? min(max(f, 0), 1) : 0
        return base + (1 - base) * pow(clamped, 0.8)
    }

    /// 0…1 position of `value` in `range` (clamped); 0 for a non-finite value or an empty range.
    static func fraction(_ value: Double, in range: ClosedRange<Double>) -> Double {
        MetricPresentation.fraction(value, range: range) ?? 0
    }

    /// The fill colour for an intensity.
    static func color(_ f: Double, increasedContrast: Bool = false) -> Color {
        Color.accentColor.opacity(opacity(f, increasedContrast: increasedContrast))
    }

    /// A 256-entry lookup from a stored byte (f · 255) to an alpha byte, for the heatmap bitmaps.
    static func alphaTable(increasedContrast: Bool) -> [UInt8] {
        (0..<256).map { UInt8((opacity(Double($0) / 255, increasedContrast: increasedContrast) * 255).rounded()) }
    }
}

/// Fixed tile heights per kind (spec 2.3), so rows align.
enum TileHeight {
    static let value: CGFloat = 72
    static let scale: CGFloat = 92
    static let trend: CGFloat = 124
    static let complication: CGFloat = 148
}

/// Colours by role that the kit draws inside `Canvas` (spec 2.2).
enum InstrumentInk {
    /// Graduations and grid: the separator colour, or secondary text under Increase Contrast.
    static func graduation(_ contrast: ColorSchemeContrast) -> Color {
        contrast == .increased ? Color.secondary : Color(nsColor: .separatorColor)
    }

    /// Tracks, empty cells and zero-flow hairlines.
    static let track = Color.primary.opacity(0.12)

    /// Series colours in their fixed order: accent, indigo, teal, gray.
    static let series: [Color] = [.accentColor, .indigo, .teal, .gray]

    /// The value colour of a state: accent while normal, the state colour otherwise.
    static func value(_ state: MetricState) -> Color { metricColor(state) }
}

extension View {
    /// The 1 pt separator stroke every tile gains under Increase Contrast (spec 2.2).
    func contrastStroke(_ contrast: ColorSchemeContrast, cornerRadius: CGFloat = NativeMetrics.cardCornerRadius) -> some View {
        overlay {
            if contrast == .increased {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            }
        }
    }
}

/// Text helpers shared by the kit.
enum KitText {
    /// "41.2 °C" split into value and unit on the thin space.
    static func split(_ formatted: String) -> (value: String, unit: String) {
        guard let range = formatted.range(of: HUDFormat.thinSpace) else { return (formatted, "") }
        return (String(formatted[..<range.lowerBound]), String(formatted[range.upperBound...]))
    }

    /// A number with its descriptor's unit and digits, or "--".
    static func value(_ number: Double?, _ descriptor: MetricDescriptor?, signed: Bool? = nil, digits: Int? = nil) -> String {
        guard let number, number.isFinite, let descriptor else { return "--" }
        return TelemetryFormat.value(number, unit: descriptor.unit, fractionDigits: digits ?? descriptor.fractionDigits,
                               signed: signed ?? MetricPresentation.isSigned(descriptor))
    }

    /// Spoken form: "7.1 watts".
    static func spoken(_ number: Double?, _ descriptor: MetricDescriptor?, digits: Int? = nil) -> String {
        guard let number, number.isFinite, let descriptor else { return "no reading" }
        let v = TelemetryFormat.value(number, unit: .none, fractionDigits: digits ?? descriptor.fractionDigits)
        let unit = HUDAccessibilityText.spokenUnit(descriptor.unit)
        return unit.isEmpty ? v : "\(v) \(unit)"
    }

    /// "Battery & Power" → "Battery & power"; words in capitals ("CPU & GPU") are kept (spec 3.2).
    static func sentenceCase(_ title: String) -> String {
        let words = title.split(separator: " ", omittingEmptySubsequences: false)
        return words.enumerated().map { index, word in
            guard index > 0 else { return String(word) }
            let s = String(word)
            return s.count > 1 && s == s.uppercased() ? s : s.lowercased()
        }.joined(separator: " ")
    }
}
