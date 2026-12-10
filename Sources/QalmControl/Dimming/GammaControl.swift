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
    /// Puts one display back as it was before qalm dimmed it. Other displays are not touched.
    func restore(_ display: UInt32)
    /// Every display qalm dimmed back as it was.
    func restoreAll()
}

/// One display's transfer table: what macOS, a calibration or another app (f.lux, Lunar) set.
struct GammaTable: Equatable, Sendable {
    var red: [Float]
    var green: [Float]
    var blue: [Float]

    func scaled(by factor: Float) -> GammaTable {
        GammaTable(red: red.map { $0 * factor }, green: green.map { $0 * factor }, blue: blue.map { $0 * factor })
    }
}

/// The CoreGraphics calls, so the baseline logic can be tested without touching a real screen.
struct GammaIO {
    var read: @MainActor (UInt32) -> GammaTable?
    var write: @MainActor (UInt32, GammaTable) -> Bool
    /// A plain linear scale, for a display whose table could not be read.
    var writeFormula: @MainActor (UInt32, Float) -> Bool
    /// `CGDisplayRestoreColorSyncSettings()`: every display back to its ColorSync profile.
    var restoreColorSync: @MainActor () -> Void

    static var live: GammaIO { GammaIO(
        read: { display in
            let capacity = CGDisplayGammaTableCapacity(display)
            guard capacity > 0 else { return nil }
            var red = [CGGammaValue](repeating: 0, count: Int(capacity))
            var green = red, blue = red
            var count: UInt32 = 0
            guard CGGetDisplayTransferByTable(display, capacity, &red, &green, &blue, &count) == .success,
                  count > 0, count <= capacity else { return nil }
            let n = Int(count)
            return GammaTable(red: Array(red.prefix(n)), green: Array(green.prefix(n)), blue: Array(blue.prefix(n)))
        },
        write: { display, table in
            guard !table.red.isEmpty, table.red.count == table.green.count, table.red.count == table.blue.count else {
                return false
            }
            return CGSetDisplayTransferByTable(display, UInt32(table.red.count), table.red, table.green, table.blue) == .success
        },
        writeFormula: { display, f in
            CGSetDisplayTransferByFormula(display, 0, f, 1, 0, f, 1, 0, f, 1) == .success
        },
        restoreColorSync: { CGDisplayRestoreColorSyncSettings() }) }
}

/// Dims by scaling each display's own transfer table, read once before its first dim, so the
/// tint another app set survives dimming and comes back after it. Undimming one display writes
/// only that display, so the others never flash. A display whose table can't be read is dimmed
/// with a plain formula and put back through ColorSync.
@MainActor final class LiveGammaControl: GammaControlling {
    private enum Baseline {
        case table(GammaTable)
        case colorSync
    }

    private let io: GammaIO
    /// What each display looked like before qalm first dimmed it; dropped when it is restored.
    private var baselines: [UInt32: Baseline] = [:]
    /// The factor qalm has on each display now.
    private var factors: [UInt32: Float] = [:]

    init(io: GammaIO = .live) { self.io = io }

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
        let f = Float(min(max(factor, DimmingFeature.floor), 1))
        // Read before the first write only: later reads would see qalm's own dimmed table.
        let baseline = baselines[display] ?? io.read(display).map(Baseline.table) ?? .colorSync
        let ok = write(f, on: display, over: baseline)
        if ok {
            baselines[display] = baseline
            factors[display] = f
        }
        return ok
    }

    func restore(_ display: UInt32) {
        guard let baseline = baselines.removeValue(forKey: display) else { return }
        factors.removeValue(forKey: display)
        if case .table(let table) = baseline, io.write(display, table) { return }
        // No table to put back: ColorSync resets every display, so dim the others again at once.
        io.restoreColorSync()
        for (other, f) in factors {
            if let base = baselines[other] { _ = write(f, on: other, over: base) }
        }
    }

    func restoreAll() {
        let saved = baselines
        baselines.removeAll()
        factors.removeAll()
        var needsColorSync = false
        for (display, baseline) in saved {
            if case .table(let table) = baseline, io.write(display, table) { continue }
            needsColorSync = true
        }
        // ColorSync resets every display, so the tables written above are written again after it.
        if needsColorSync {
            io.restoreColorSync()
            for (display, baseline) in saved {
                if case .table(let table) = baseline { _ = io.write(display, table) }
            }
        }
    }

    private func write(_ f: Float, on display: UInt32, over baseline: Baseline) -> Bool {
        switch baseline {
        case .table(let table): return io.write(display, table.scaled(by: f))
        case .colorSync: return io.writeFormula(display, f)
        }
    }
}
