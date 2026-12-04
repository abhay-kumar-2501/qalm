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
        /// The owner's bundle identifier (from its PID), never the localized owner name.
        var bundleID: String?
        var layer: Int
        var bounds: CGRect
        var onScreen: Bool
        var alpha: Double
    }

    /// Owners that draw the pop-up on macOS 26 (Control Center) and earlier (OSDUIHelper).
    static let bundleIDs: Set<String> = ["com.apple.controlcenter", "com.apple.OSDUIHelper"]
    /// The menu bar's status items are layer 25; the pop-up sits above.
    static let minimumLayer = 26
    /// Control Center keeps a 352 × 152 container at the top right even while nothing shows
    /// (read on macOS 26, MacBook Air): never taken for the pop-up.
    static let hiddenContainer = CGSize(width: 352, height: 152)
    /// Where the pop-up's glass usually is (inside that container, 24 pt in, 20 pt from the right).
    static let usualInset: CGFloat = 24
    static let usualRightMargin: CGFloat = 20
    static let gap: CGFloat = 8
    static let pillHeight: CGFloat = 44
    /// The pop-up shows within this far of the top of the menu-bar display.
    static let topBand: CGFloat = 200

    /// The visible pop-up on `screen`, if any.
    static func hud(in windows: [Window], screen: CGRect) -> CGRect? {
        windows.first { w in
            guard let id = w.bundleID, bundleIDs.contains(id), w.layer >= minimumLayer, w.onScreen, w.alpha > 0.01
            else { return false }
            let b = w.bounds
            return b.size != hiddenContainer
                && (150...600).contains(b.width) && (36...200).contains(b.height)
                && screen.intersects(b) && b.minY - screen.minY < topBand && b.midX > screen.midX
        }?.bounds
    }

    /// The pop-up's usual glass on `screen` (fallback when it is not found).
    static func usualGlass(screen: CGRect) -> CGRect {
        CGRect(x: screen.maxX - usualRightMargin - hiddenContainer.width, y: screen.minY,
               width: hiddenContainer.width, height: hiddenContainer.height).insetBy(dx: usualInset, dy: usualInset)
    }

    /// The pill's frame (CoreGraphics coordinates): `gap` under the pop-up's glass, the same
    /// width, kept on `screen`.
    static func pillFrame(glass: CGRect, screen: CGRect) -> CGRect {
        var frame = CGRect(x: glass.minX, y: glass.maxY + gap, width: max(glass.width, 200), height: pillHeight)
        frame.origin.x = min(max(frame.minX, screen.minX + gap), screen.maxX - gap - frame.width)
        return frame
    }

    /// CoreGraphics (top-left origin) to AppKit (bottom-left origin of the main display).
    static func appKitFrame(_ cg: CGRect, mainScreenHeight: CGFloat) -> CGRect {
        CGRect(x: cg.minX, y: mainScreenHeight - cg.maxY, width: cg.width, height: cg.height)
    }
}
