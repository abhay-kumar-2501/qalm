import Foundation
import QalmCore
import Synchronization

/// How a device start went. Only `unsupported` is permanent for the session; the others may
/// work on a later try (a device that appears, a start that succeeds after wake).
enum ForceStartResult: Sendable, Equatable {
    case started
    /// A MultitouchSupport symbol is missing, or this macOS has no known contact layout.
    case unsupported
    /// No built-in, force-capable device in the list (or no list at all).
    case noDevice
    /// The device was found but `MTDeviceStart` failed.
    case startFailed
}

/// The device half of the force stream, so `LiveTrackpadForce` can be tested without the
/// framework. Main-actor confined; `onFrame` is called on whatever thread the device uses.
@MainActor protocol ForceDeviceBackend: AnyObject {
    /// Finds the device, registers for frames and starts it, and says why when it could not;
    /// nothing keeps running then.
    func start(_ onFrame: @escaping @Sendable (ForceFrame) -> Void) -> ForceStartResult
    /// Stops the device and unregisters. Afterwards `onFrame` is never called again.
    func stop()
    /// The device's family ID and surface, once `start` has found it (nil before, or unknown).
    var deviceFamilyID: Int? { get }
    var surface: TrackpadSurface? { get }
}

extension ForceDeviceBackend {
    var deviceFamilyID: Int? { nil }
    var surface: TrackpadSurface? { nil }
}

// Signatures follow OpenMultitouchSupport's header (docs/SENSORS.md, "Signatures verified on this Mac").
typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
typealias MTDeviceBoolFn = @convention(c) (UnsafeMutableRawPointer) -> Bool
typealias MTContactFrameCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Void
typealias MTRegisterContactFrameCallbackFn = @convention(c) (UnsafeMutableRawPointer, MTContactFrameCallback) -> Void
typealias MTDeviceStartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
typealias MTDeviceStopFn = @convention(c) (UnsafeMutableRawPointer) -> Int32
// Optional, as in TrackpadInfoProbe: (device, int32 *) -> status; (device, int32 *, int32 *) -> status, 1/100 mm.
typealias MTDeviceIntFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>) -> Int32
typealias MTDeviceDimensionsFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32

/// The C callback cannot capture context, so it finds its handler here by device pointer
/// (as a `UInt` bit pattern). Set before `MTDeviceStart`, removed before `MTDeviceStop`.
enum ContactFrameRegistry {
    struct Entry: Sendable {
        let layout: ContactLayout
        let onFrame: @Sendable (ForceFrame) -> Void
        /// Closed by `stop()` before anything else, so a frame already past the registry lookup
        /// on MultitouchSupport's thread is dropped instead of delivered after the stop.
        var gate = FrameGate()
    }

    private static let entries = Mutex<[UInt: Entry]>([:])

    static func set(_ device: UInt, _ entry: Entry?) {
        entries.withLock { $0[device] = entry }
    }

    static var count: Int { entries.withLock { $0.count } }

    static func contains(_ device: UInt) -> Bool { entries.withLock { $0[device] != nil } }

    /// Runs on MultitouchSupport's thread. The touch buffer is valid only during the call, so it
    /// is parsed into a value here.
    static func dispatch(device: UnsafeMutableRawPointer?, touches: UnsafeMutableRawPointer?, count: Int32, timestamp: Double) {
        guard let device, let entry = entries.withLock({ $0[UInt(bitPattern: device)] }) else { return }
        let n = Int(count)
        guard n >= 0, n <= ContactFrameParser.maxContacts else { return }
        let bytes: UnsafeRawBufferPointer
        if n == 0 {
            bytes = UnsafeRawBufferPointer(start: nil, count: 0)
        } else if let touches {
            bytes = UnsafeRawBufferPointer(start: touches, count: n * entry.layout.stride)
        } else {
            return
        }
        if let frame = ContactFrameParser.parse(bytes, count: n, timestamp: timestamp, layout: entry.layout),
           entry.gate.isOpen {
            entry.onFrame(frame)
        }
    }
}

/// Open while a start's frames may be delivered; `close()` is final.
final class FrameGate: Sendable {
    private let open = Mutex(true)
    var isOpen: Bool { open.withLock { $0 } }
    func close() { open.withLock { $0 = false } }
}

/// One C function for every device; registered and unregistered by the same pointer.
let contactFrameCallback: MTContactFrameCallback = { device, touches, count, timestamp, _ in
    ContactFrameRegistry.dispatch(device: device, touches: touches, count: count, timestamp: timestamp)
}

/// The built-in Force Touch trackpad through MultitouchSupport (X class). Nothing is loaded in
/// `init`. The symbols are loaded on the first successful `start` and kept; a failed attempt is
/// not remembered, so a later `start` tries again. The device list and the device pointer are
/// acquired from `MTDeviceCreateList` on every `start` and dropped on `stop`.
@MainActor final class MultitouchForceBackend: ForceDeviceBackend {
    private struct Symbols {
        let createList: MTDeviceCreateListFn
        let isBuiltIn: MTDeviceBoolFn
        let supportsForce: MTDeviceBoolFn
        let register: MTRegisterContactFrameCallbackFn
        let unregister: MTRegisterContactFrameCallbackFn?
        let start: MTDeviceStartFn
        let stop: MTDeviceStopFn
    }

    private let osMajor: Int
    private var symbols: Symbols?
    private var layout: ContactLayout?
    /// The list from `MTDeviceCreateList`, kept retained so the device pointer stays valid.
    ///
    /// It is kept after `stop()` until the next start re-enumerates: whether MultitouchSupport's
    /// callback thread holds its own reference to the device is unknown, so the device stays alive
    /// past the stop. While it is alive no new device can take its address, so `registeredDevice`
    /// can only match the very device it was registered on.
    private var deviceList: CFArray?
    /// The gate of the running start's registry entry.
    private var gate: FrameGate?
    private var device: UnsafeMutableRawPointer?
    /// The device the callback is registered on (its pointer bit pattern), if any.
    private var registeredDevice: UInt?
    private(set) var isRunning = false
    /// This device's key in `ContactFrameRegistry` while it is chosen (for the live test, which
    /// checks its own entry; other tests may hold entries of their own).
    var registryKey: UInt? { device.map { UInt(bitPattern: $0) } }
    /// Built-in, force-capable devices found (for the live test).
    private(set) var forceDeviceCount = 0
    private(set) var deviceFamilyID: Int?
    private(set) var surface: TrackpadSurface?

    init(osMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) {
        self.osMajor = osMajor
    }

    private func loadSymbols() -> Symbols? {
        if let symbols { return symbols }
        let fw = PrivateSymbol.multitouchSupport
        guard let createList = PrivateSymbol.load(framework: fw, symbol: "MTDeviceCreateList", as: MTDeviceCreateListFn.self),
              let isBuiltIn = PrivateSymbol.load(framework: fw, symbol: "MTDeviceIsBuiltIn", as: MTDeviceBoolFn.self),
              let supportsForce = PrivateSymbol.load(framework: fw, symbol: "MTDeviceSupportsForce", as: MTDeviceBoolFn.self),
              let register = PrivateSymbol.load(framework: fw, symbol: "MTRegisterContactFrameCallback",
                                                as: MTRegisterContactFrameCallbackFn.self),
              let start = PrivateSymbol.load(framework: fw, symbol: "MTDeviceStart", as: MTDeviceStartFn.self),
              let stop = PrivateSymbol.load(framework: fw, symbol: "MTDeviceStop", as: MTDeviceStopFn.self)
        else { return nil }
        let unregister = PrivateSymbol.load(framework: fw, symbol: "MTUnregisterContactFrameCallback",
                                            as: MTRegisterContactFrameCallbackFn.self)
        let loaded = Symbols(createList: createList, isBuiltIn: isBuiltIn, supportsForce: supportsForce,
                             register: register, unregister: unregister, start: start, stop: stop)
        symbols = loaded
        return loaded
    }

    /// Loads the symbols (once) and enumerates the devices afresh, picking the first built-in one
    /// that supports force. The first call is a MultitouchSupport call (quarantine inflight
    /// before it). Nothing is cached on failure. Does nothing while the device runs.
    func resolve() -> Bool { resolveDevice() == .started }

    private func resolveDevice() -> ForceStartResult {
        if isRunning { return .started }
        guard let layout = ContactLayout.forOS(major: osMajor), let symbols = loadSymbols() else { return .unsupported }
        releaseDevice()
        guard let list = symbols.createList()?.takeRetainedValue() else { return .noDevice }
        var chosen: UnsafeMutableRawPointer?
        var found = 0
        for index in 0..<CFArrayGetCount(list) {
            guard let raw = CFArrayGetValueAtIndex(list, index) else { continue }
            let candidate = UnsafeMutableRawPointer(mutating: raw)
            if symbols.isBuiltIn(candidate) && symbols.supportsForce(candidate) {
                found += 1
                if chosen == nil { chosen = candidate }
            }
        }
        forceDeviceCount = found
        guard let chosen else { return .noDevice }
        let fw = PrivateSymbol.multitouchSupport
        deviceFamilyID = nil
        if let familyFn = PrivateSymbol.load(framework: fw, symbol: "MTDeviceGetFamilyID", as: MTDeviceIntFn.self) {
            var family: Int32 = 0
            if familyFn(chosen, &family) == 0 { deviceFamilyID = Int(family) }
        }
        var width: Int32 = 0, height: Int32 = 0
        if let dims = PrivateSymbol.load(framework: fw, symbol: "MTDeviceGetSensorSurfaceDimensions", as: MTDeviceDimensionsFn.self),
           dims(chosen, &width, &height) != 0 {
            width = 0
            height = 0
        }
        surface = TrackpadSurface(isBuiltIn: true, widthMillimeters: Double(width) / 100, heightMillimeters: Double(height) / 100)
        self.layout = layout
        adopt(list, chosen: chosen)
        device = chosen
        return .started
    }

    /// Drops the device pointer; the list that keeps the device alive stays until the next
    /// enumeration replaces it. The registration record goes once the callback is unregistered;
    /// without the unregister symbol it stays, so the same live device is never registered twice
    /// (that would double every frame). `deviceFamilyID` and `surface` stay readable until the
    /// next `start`.
    private func releaseDevice() {
        unregisterIfPossible()
        device = nil
    }

    /// Replaces the retained list. Once the old list is released its devices may be freed and a
    /// new device could reuse an address, so a registration record kept for the old list
    /// (unregister symbol missing) is forgotten with it unless the same device is still chosen.
    private func adopt(_ list: CFArray, chosen: UnsafeMutableRawPointer) {
        if registeredDevice != UInt(bitPattern: chosen) { registeredDevice = nil }
        deviceList = list
    }

    func start(_ onFrame: @escaping @Sendable (ForceFrame) -> Void) -> ForceStartResult {
        guard !isRunning else { return .started }
        let resolved = resolveDevice()
        guard resolved == .started else { return resolved }
        guard let symbols, let device, let layout else { return .unsupported }
        let key = UInt(bitPattern: device)
        let gate = FrameGate()
        ContactFrameRegistry.set(key, .init(layout: layout, onFrame: onFrame, gate: gate))
        // Without the unregister symbol a second registration on the same device would double
        // every frame, so register only on a device that isn't registered yet.
        if registeredDevice != key {
            symbols.register(device, contactFrameCallback)
            registeredDevice = key
        }
        guard symbols.start(device, 0) == 0 else {
            gate.close()
            ContactFrameRegistry.set(key, nil)
            releaseDevice()
            return .startFailed
        }
        self.gate = gate
        isRunning = true
        return .started
    }

    func stop() {
        guard isRunning, let symbols, let device else { return }
        gate?.close()
        gate = nil
        ContactFrameRegistry.set(UInt(bitPattern: device), nil)
        unregisterIfPossible()
        _ = symbols.stop(device)
        isRunning = false
        releaseDevice()
    }

    /// Unregisters the callback from the current device when the symbol exists, and only then
    /// forgets the registration.
    private func unregisterIfPossible() {
        guard let registeredDevice, let unregister = symbols?.unregister, let device,
              UInt(bitPattern: device) == registeredDevice else { return }
        unregister(device, contactFrameCallback)
        self.registeredDevice = nil
    }
}
