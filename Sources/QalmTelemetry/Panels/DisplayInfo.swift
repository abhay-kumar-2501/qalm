import AppKit
import CoreGraphics
import QalmCore

// Display info panel (spec 10.12): panel identity, the current mode and every available mode
// (read-only, HiDPI marked), refresh rate, colour profile, nits, EDR and notch geometry come from
// the DSP leaves; the mode list comes from `CGDisplayCopyAllDisplayModes`. The decoded EDID of an
// external display could not be probed (no display was connected), so that block is U and stays
// hidden until verified.

public struct DisplayModeInfo: Equatable, Sendable, Identifiable {
    public var width: Int            // points
    public var height: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var refreshRate: Double   // Hz; 0 when the mode does not report one
    public var isCurrent: Bool

    public init(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refreshRate: Double, isCurrent: Bool = false) {
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
        self.isCurrent = isCurrent
    }

    public var isHiDPI: Bool { pixelWidth > width }
    public var id: String { "\(width)x\(height)x\(pixelWidth)@\(Int(refreshRate.rounded()))" }

    /// `1470 × 956 @ 120 Hz · HiDPI`.
    public var label: String {
        var text = "\(width) × \(height)"
        if refreshRate > 0 { text += " @ \(Int(refreshRate.rounded())) Hz" }
        if isHiDPI { text += " · HiDPI" }
        return text
    }
}

public struct DisplayDescription: Equatable, Sendable, Identifiable {
    public var id: UInt32
    public var name: String
    public var isBuiltIn: Bool
    public var modes: [DisplayModeInfo]

    public init(id: UInt32, name: String, isBuiltIn: Bool, modes: [DisplayModeInfo]) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.modes = modes
    }

    public var current: DisplayModeInfo? { modes.first(where: \.isCurrent) }
}

public protocol DisplayModeProviding: Sendable {
    func displays() -> [DisplayDescription]
}

public enum DisplayModeList {
    /// Largest first, then by refresh rate; duplicates (the same size, density and rate) collapse;
    /// the current mode is kept even when a duplicate hides it.
    public static func normalized(_ modes: [DisplayModeInfo]) -> [DisplayModeInfo] {
        var seen = Set<String>()
        var result: [DisplayModeInfo] = []
        let sorted = modes.sorted {
            if $0.pixelWidth != $1.pixelWidth { return $0.pixelWidth > $1.pixelWidth }
            if $0.pixelHeight != $1.pixelHeight { return $0.pixelHeight > $1.pixelHeight }
            if $0.refreshRate != $1.refreshRate { return $0.refreshRate > $1.refreshRate }
            return $0.isCurrent && !$1.isCurrent
        }
        for mode in sorted where seen.insert(mode.id).inserted { result.append(mode) }
        return result
    }
}

/// Reads displays and modes with public CoreGraphics and AppKit API. Nothing is changed.
public struct SystemDisplayModes: DisplayModeProviding {
    public init() {}

    public func displays() -> [DisplayDescription] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { id in
            let current = CGDisplayCopyDisplayMode(id)
            let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
            let all = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
            let modes = all.filter { $0.isUsableForDesktopGUI() }.map { mode in
                DisplayModeInfo(width: mode.width, height: mode.height, pixelWidth: mode.pixelWidth,
                                pixelHeight: mode.pixelHeight, refreshRate: mode.refreshRate,
                                isCurrent: current.map { $0 == mode } ?? false)
            }
            return DisplayDescription(id: id, name: Self.name(of: id), isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                                      modes: DisplayModeList.normalized(modes))
        }
    }

    @MainActor private static func screenName(_ id: CGDirectDisplayID) -> String? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }?.localizedName
    }

    private static func name(of id: CGDirectDisplayID) -> String {
        let fallback = CGDisplayIsBuiltin(id) != 0 ? "Built-in display" : "External display"
        guard Thread.isMainThread else { return fallback }
        return MainActor.assumeIsolated { screenName(id) } ?? fallback
    }
}
