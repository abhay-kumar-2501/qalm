import AppKit
import CoreGraphics
import Foundation
import QalmCore

/// Geometry, timing, EDR, colour profile, identity, notch, display modes and external displays
/// from public NSScreen and CGDisplay APIs (class P). Event-driven: display reconfiguration
/// (`CGDisplayRegisterReconfigurationCallback`) and `NSApplication.didChangeScreenParametersNotification`
/// re-emit everything. EDR headroom moves with brightness and HDR content, so it accepts `live`.
final class DisplayGeometryProbe: SensorProbe, @unchecked Sendable {
    static let id = "display.screens"
    static let isUndocumented = false
    static let title = "Screens, modes and external displays (NSScreen, CGDisplay)"
    static let metricIDs: [MetricID] = [
        "display.edrHeadroom", "display.edrPotential", "display.refreshRate", "display.resolution",
        "display.backingScale", "display.physicalSize", "display.ppi", "display.colorProfile",
        "display.vendorModel", "display.notch", "display.external.list", "display.modes",
    ]

    /// What AppKit knows about one screen, read on the main thread.
    struct ScreenInfo: Sendable {
        var displayID: CGDirectDisplayID
        var name: String
        var frame: CGRect
        var visibleFrame: CGRect
        var backingScale: Double
        var maximumFPS: Int
        var edr: Double
        var edrPotential: Double
        var colorProfile: String?
        var notch: NotchInfo?
    }

    @MainActor static func screens() -> [ScreenInfo] {
        NSScreen.screens.compactMap { s in
            guard let number = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return ScreenInfo(displayID: number.uint32Value, name: s.localizedName, frame: s.frame,
                              visibleFrame: s.visibleFrame, backingScale: Double(s.backingScaleFactor),
                              maximumFPS: s.maximumFramesPerSecond,
                              edr: Double(s.maximumExtendedDynamicRangeColorComponentValue),
                              edrPotential: Double(s.maximumPotentialExtendedDynamicRangeColorComponentValue),
                              colorProfile: s.colorSpace?.localizedName, notch: ScreenGeometry.notch(of: s))
        }
    }

    // MARK: Cached mode lists (CGDisplayCopyAllDisplayModes costs ~4 ms; refreshed on reconfiguration)

    private struct ModeCache {
        var key = ""
        var modes: [CGDirectDisplayID: [DisplayFormat.DisplayMode]] = [:]
        var native: [CGDirectDisplayID: CGSize] = [:]
    }

    private let lock = NSLock()
    private var cache = ModeCache()

    static func mode(_ m: CGDisplayMode) -> DisplayFormat.DisplayMode {
        DisplayFormat.DisplayMode(points: CGSize(width: m.width, height: m.height),
                                  pixels: CGSize(width: m.pixelWidth, height: m.pixelHeight), refresh: m.refreshRate)
    }

    private static let nativeFlag: UInt32 = 0x0200_0000  // kDisplayModeNativeFlag (IOGraphicsTypes.h)

    private func modes(for ids: [CGDirectDisplayID]) -> ModeCache {
        let key = ids.map { id -> String in
            let m = CGDisplayCopyDisplayMode(id)
            return "\(id):\(m?.pixelWidth ?? 0)x\(m?.pixelHeight ?? 0)@\(m?.refreshRate ?? 0)"
        }.joined(separator: ",")
        lock.lock()
        defer { lock.unlock() }
        if cache.key == key { return cache }
        var fresh = ModeCache(key: key)
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        for id in ids {
            let all = (CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode]) ?? []
            let usable = all.filter { $0.isUsableForDesktopGUI() }
            fresh.modes[id] = usable.map(Self.mode)
            let native = all.filter { $0.ioFlags & Self.nativeFlag != 0 }.max { $0.pixelWidth < $1.pixelWidth }
                ?? all.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
            if let native { fresh.native[id] = CGSize(width: native.pixelWidth, height: native.pixelHeight) }
        }
        cache = fresh
        return fresh
    }

    // MARK: Probe

    func discover() -> [MetricDescriptor] {
        guard let primary = DisplayList.primary() else { return [] }
        let screens = DisplayMainThread.run { Self.screens() }
        let src = MetricSource.publicAPI("NSScreen")
        let cg = MetricSource.publicAPI("CGDisplay")
        let x = MetricUnit.custom("×")
        var out: [MetricDescriptor] = [
            .leaf("display.edrHeadroom", "EDR headroom", short: "EDR", unit: x,
                  source: .publicAPI("NSScreen.maximumExtendedDynamicRangeColorComponentValue"), maxDemand: .live,
                  range: 1...16, digits: 2, history: true,
                  note: "1.0 while nothing on screen uses HDR"),
            .leaf("display.edrPotential", "EDR potential", short: "EDR+", unit: x,
                  source: .publicAPI("NSScreen.maximumPotentialExtendedDynamicRangeColorComponentValue"), maxDemand: .event,
                  digits: 2),
            .leaf("display.refreshRate", "Refresh rate", short: "HZ", unit: .hertz,
                  source: .publicAPI("CGDisplayMode.refreshRate, NSScreen.maximumFramesPerSecond"), maxDemand: .event),
            .leaf("display.resolution", "Resolution", short: "RES", unit: .none, source: cg, maxDemand: .event,
                  note: "Looks-like size in points, backing store in pixels, and the native panel size"),
            .leaf("display.backingScale", "Backing scale", short: "SCL", unit: x,
                  source: .publicAPI("NSScreen.backingScaleFactor"), maxDemand: .event, digits: 1),
            .leaf("display.colorProfile", "Colour profile", short: "ICC", unit: .none,
                  source: .publicAPI("NSScreen.colorSpace.localizedName"), maxDemand: .event),
            .leaf("display.vendorModel", "Vendor and model", short: "VND", unit: .none,
                  source: .publicAPI("CGDisplayVendorNumber, CGDisplayModelNumber"), maxDemand: .event,
                  note: "Serial omitted on purpose"),
            .leaf("display.external.list", "External displays", short: "EXT", unit: .none, source: src, maxDemand: .event,
                  identifying: true, note: "Names come from the displays; AirPlay and Sidecar names may contain a person's name"),
            .leaf("display.modes", "Display modes", short: "MODE", unit: .none,
                  source: .publicAPI("CGDisplayCopyAllDisplayModes"), maxDemand: .event,
                  note: "Modes usable for the desktop, as looks-like sizes; * is the current one"),
        ]
        let mm = CGDisplayScreenSize(primary)
        if mm.width > 0, mm.height > 0 {
            out.append(.leaf("display.physicalSize", "Physical size", short: "SIZE", unit: .none,
                             source: .publicAPI("CGDisplayScreenSize"), maxDemand: .event))
            out.append(.leaf("display.ppi", "Pixel density", short: "PPI", unit: .custom("ppi"),
                             source: .derived("native pixels ÷ CGDisplayScreenSize"), maxDemand: .event))
        }
        if screens.contains(where: { $0.notch != nil }) {
            out.append(.leaf("display.notch", "Notch", short: "NTCH", unit: .none,
                             source: .publicAPI("NSScreen.safeAreaInsets, auxiliaryTopLeftArea/RightArea, visibleFrame"),
                             maxDemand: .event, note: "AppKit coordinates (origin bottom-left)"))
        }
        return out
    }

    func sample() -> [MetricReading] {
        let ids = DisplayList.active()
        guard !ids.isEmpty, let primary = DisplayList.primary() else { return [] }
        let screens = DisplayMainThread.run { Self.screens() }
        let cached = modes(for: ids)
        let now = Date()
        var out: [MetricReading] = []
        let screen = screens.first { $0.displayID == primary }
        let current = CGDisplayCopyDisplayMode(primary).map(Self.mode)

        if let screen {
            out.append(.number("display.edrHeadroom", screen.edr, at: now))
            out.append(.number("display.edrPotential", screen.edrPotential, at: now))
            out.append(.number("display.backingScale", screen.backingScale, at: now))
            if let name = screen.colorProfile { out.append(.text("display.colorProfile", name, at: now)) }
        }
        let modeRefresh = current?.refresh ?? 0
        let refresh = modeRefresh > 0 ? modeRefresh : Double(screen?.maximumFPS ?? 0)
        if refresh > 0 { out.append(.number("display.refreshRate", refresh, at: now)) }
        if let current {
            out.append(.text("display.resolution",
                             DisplayFormat.resolutionText(points: current.points, pixels: current.pixels,
                                                          native: cached.native[primary]), at: now))
        }
        let mm = CGDisplayScreenSize(primary)
        if mm.width > 0, mm.height > 0 {
            out.append(.text("display.physicalSize", DisplayFormat.physicalSizeText(mm), at: now))
            if let native = cached.native[primary], let ppi = DisplayFormat.ppi(nativePixels: native, physicalMM: mm) {
                out.append(.number("display.ppi", ppi.rounded(), at: now))
            }
        }
        out.append(.text("display.vendorModel",
                         DisplayFormat.vendorModelText(vendor: CGDisplayVendorNumber(primary), model: CGDisplayModelNumber(primary)),
                         at: now))
        if let modes = cached.modes[primary], !modes.isEmpty {
            out.append(.text("display.modes", DisplayFormat.modesText(modes, current: current), at: now))
        }
        if let notched = screens.first(where: { $0.notch != nil }), let notch = notched.notch {
            let bar = notched.frame.maxY - notched.visibleFrame.maxY
            out.append(.text("display.notch", DisplayFormat.notchText(notch, menuBarHeight: bar > 0 ? bar : notch.menuBarHeight), at: now))
        } else {
            out.append(.text("display.notch", "None on the active displays", at: now))
        }
        let externals = ids.filter { CGDisplayIsBuiltin($0) == 0 }.compactMap { id -> DisplayFormat.ExternalDisplay? in
            guard let mode = CGDisplayCopyDisplayMode(id).map(Self.mode) else { return nil }
            let name = screens.first { $0.displayID == id }?.name ?? "Display \(CGDisplayModelNumber(id))"
            return DisplayFormat.ExternalDisplay(name: name, mode: mode)
        }
        out.append(.text("display.external.list", DisplayFormat.externalListText(externals), at: now))
        return out
    }

    // MARK: Events

    private final class EventBox: @unchecked Sendable {
        let emit: @Sendable ([MetricReading]) -> Void
        weak var probe: DisplayGeometryProbe?
        private let lock = NSLock()
        private var pending = false
        private var cancelled = false
        init(_ emit: @escaping @Sendable ([MetricReading]) -> Void, _ probe: DisplayGeometryProbe) {
            self.emit = emit
            self.probe = probe
        }

        /// Reconfiguration arrives as a burst (begin, then one callback per display and flag);
        /// coalesce into one emit a quarter second after the first.
        func changed() {
            lock.lock()
            let schedule = !pending && !cancelled
            pending = true
            lock.unlock()
            guard schedule else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
                lock.lock()
                pending = false
                let live = !cancelled
                lock.unlock()
                if live, let probe { emit(probe.sample()) }
            }
        }

        /// After `stopEvents`: a coalesced emit still in flight is dropped.
        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
    }

    /// One function for register and remove (removal matches on the pointer and the context).
    private static let reconfigured: CGDisplayReconfigurationCallBack = { _, flags, context in
        guard let context, !flags.contains(.beginConfigurationFlag) else { return }
        Unmanaged<EventBox>.fromOpaque(context).takeUnretainedValue().changed()
    }

    private var eventBox: Unmanaged<EventBox>?
    private var screenObserver: (any NSObjectProtocol)?

    var hasEvents: Bool { true }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        stopEvents()
        let box = Unmanaged.passRetained(EventBox(emit, self))
        eventBox = box
        CGDisplayRegisterReconfigurationCallback(Self.reconfigured, box.toOpaque())
        let unretained = box.takeUnretainedValue()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil) { _ in
            unretained.changed()
        }
    }

    func stopEvents() {
        if let box = eventBox {
            CGDisplayRemoveReconfigurationCallback(Self.reconfigured, box.toOpaque())
            box.takeUnretainedValue().cancel()
        }
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
        eventBox?.release()
        eventBox = nil
    }
}
