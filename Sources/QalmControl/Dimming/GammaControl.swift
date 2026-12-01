import AppKit
import CoreGraphics

struct DimDisplay: Equatable, Sendable {
    let id: UInt32               // CGDirectDisplayID
    let name: String
    let isMain: Bool
}

/// The CoreGraphics side of dimming. The live implementation is the only code in qalm that
/// calls `CGSetDisplayTransfer…` (spec 13, checked by scripts/check-isolation.sh).
@MainActor protocol GammaControlling: AnyObject {
    func displays() -> [DimDisplay]
    func displayUnderPointer() -> UInt32?
    /// Scales every channel by `factor` (0.15...1) on one display. False on failure.
    func apply(factor: Double, to display: UInt32) -> Bool
    /// `CGDisplayRestoreColorSyncSettings()`: every display back to its ColorSync profile.
    func restoreAll()
}

@MainActor final class LiveGammaControl: GammaControlling {
    init() {}

    func displays() -> [DimDisplay] {
        let main = CGMainDisplayID()
        return NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = number.uint32Value
            return DimDisplay(id: id, name: screen.localizedName, isMain: id == main)
        }
    }

    func displayUnderPointer() -> UInt32? {
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        return number.uint32Value
    }

    func apply(factor: Double, to display: UInt32) -> Bool {
        let f = CGGammaValue(min(max(factor, DimmingFeature.floor), 1))
        return CGSetDisplayTransferByFormula(display, 0, f, 1, 0, f, 1, 0, f, 1) == .success
    }

    func restoreAll() {
        CGDisplayRestoreColorSyncSettings()
    }
}
