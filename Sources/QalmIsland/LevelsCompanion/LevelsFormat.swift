import CoreGraphics
import Foundation
import QalmCore

/// What the levels pill shows: one line beside the system's volume or brightness pop-up.
struct LevelsReadout: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case volume, brightness, keyboard }

    var kind: Kind
    /// "−18 dB · 45% · AirPods Pro", "≈ 312 nits · 62%", "Muted · MacBook Air Speakers".
    var text: String
    /// A short second line ("dB not reported by this device"), or nil.
    var detail: String?
    /// 0...1 for the bar, nil when there is no level (fixed-volume device).
    var level: Double?
    var symbol: String
}

/// Pure formatting for every case of section F; never invents a number it did not read.
enum LevelsFormat {
    static let separator = " · "

    /// Volume. `percent` nil with a device means the device sets its own volume (HDMI, AirPlay).
    static func volume(percent: Double?, decibels: Double?, muted: Bool, device: String?) -> LevelsReadout? {
        let name = device.flatMap { $0.isEmpty ? nil : $0 }
        if muted {
            return LevelsReadout(kind: .volume, text: join(["Muted", name]), detail: nil, level: 0,
                                 symbol: "speaker.slash.fill")
        }
        guard let percent else {
            guard let name else { return nil }
            return LevelsReadout(kind: .volume, text: join([name]), detail: "Volume set on the device", level: nil,
                                 symbol: "hifispeaker.fill")
        }
        let level = min(max(percent / 100, 0), 1)
        let symbol = level == 0 ? "speaker.fill" : level < 0.34 ? "speaker.wave.1.fill"
            : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        let db = decibels.map(decibelText)
        return LevelsReadout(kind: .volume, text: join([db, percentText(percent), name]),
                             detail: db == nil ? "dB not reported by this device" : nil, level: level, symbol: symbol)
    }

    /// Brightness. Nothing at all when neither the luminance nor the slider was read.
    static func brightness(nits: Double?, estimated: Bool, percent: Double?) -> LevelsReadout? {
        guard nits != nil || percent != nil else { return nil }
        let nitsText = nits.map { (estimated ? "≈ " : "") + "\(Int($0.rounded())) nits" }
        let level = percent.map { min(max($0 / 100, 0), 1) }
        return LevelsReadout(kind: .brightness, text: join([nitsText, percent.map(percentText)]), detail: nil,
                             level: level, symbol: (level ?? 1) < 0.5 ? "sun.min.fill" : "sun.max.fill")
    }

    /// Keyboard backlight %.
    static func keyboard(percent: Double?) -> LevelsReadout? {
        guard let percent else { return nil }
        return LevelsReadout(kind: .keyboard, text: percentText(percent), detail: nil,
                             level: min(max(percent / 100, 0), 1), symbol: "light.max")
    }

    /// "−18 dB" (a true minus sign), "0 dB".
    static func decibelText(_ db: Double) -> String {
        let rounded = Int(db.rounded())
        return rounded < 0 ? "\u{2212}\(-rounded) dB" : "\(rounded) dB"
    }

    /// "45%": no space, as macOS writes a level.
    static func percentText(_ percent: Double) -> String { "\(Int(percent.rounded()))%" }

    private static func join(_ parts: [String?]) -> String { parts.compactMap { $0 }.joined(separator: separator) }
}

/// Finds the system's volume or brightness pop-up in a read-only window list and places the
/// pill against it. Pure: the list comes from `CGWindowListCopyWindowInfo` in the app.
enum HUDLocator {
    /// One window of the list, in CoreGraphics coordinates (origin top-left of the main display).
    struct Window: Equatable, Sendable {
        var owner: String
        var layer: Int
        var bounds: CGRect
        var onScreen: Bool
        var alpha: Double
    }

    /// Owners that draw the pop-up on macOS 26 (Control Center) and earlier (OSDUIHelper).
    static let owners: Set<String> = ["Control Center", "OSDUIHelper"]
    /// The menu bar's status items are layer 25; the pop-up sits above.
    static let minimumLayer = 26
    /// The pop-up's window holds its shadow; the glass inside is inset by about this much.
    static let shadowInset: CGFloat = 24
    /// Measured on macOS 26 (MacBook Air): the window is 352 × 152 at the top right, 20 pt in.
    static let usualSize = CGSize(width: 352, height: 152)
    static let usualRightMargin: CGFloat = 20
    static let gap: CGFloat = 8
    static let pillHeight: CGFloat = 44

    /// The visible pop-up window, if any (the container is kept but off screen when hidden).
    static func hud(in windows: [Window]) -> CGRect? {
        windows.first { w in
            owners.contains(w.owner) && w.layer >= minimumLayer && w.onScreen && w.alpha > 0.01
                && (150...600).contains(w.bounds.width) && (40...300).contains(w.bounds.height)
        }?.bounds
    }

    /// Where the pop-up's window usually is on a screen whose top-right is `screenTopRight`.
    static func usualHUD(screen: CGRect) -> CGRect {
        CGRect(x: screen.maxX - usualRightMargin - usualSize.width, y: screen.minY,
               width: usualSize.width, height: usualSize.height)
    }

    /// The pill's frame (CoreGraphics coordinates): under the pop-up's glass, the same width,
    /// `gap` below it, kept on `screen`.
    static func pillFrame(hud: CGRect, screen: CGRect) -> CGRect {
        let glass = hud.insetBy(dx: shadowInset, dy: shadowInset)
        var frame = CGRect(x: glass.minX, y: glass.maxY + gap, width: max(glass.width, 200), height: pillHeight)
        frame.origin.x = min(max(frame.minX, screen.minX + gap), screen.maxX - gap - frame.width)
        return frame
    }

    /// CoreGraphics (top-left origin) to AppKit (bottom-left origin of the main display).
    static func appKitFrame(_ cg: CGRect, mainScreenHeight: CGFloat) -> CGRect {
        CGRect(x: cg.minX, y: mainScreenHeight - cg.maxY, width: cg.width, height: cg.height)
    }
}
