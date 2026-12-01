import Foundation
import Synchronization

/// The only way this target reaches undocumented C symbols and private frameworks (spec 4.4).
///
/// `dlopen` (`RTLD_LAZY | RTLD_LOCAL`) and `dlsym`. A missing framework or symbol returns nil, so
/// the probe's `discover()` returns [] and its metrics hide themselves; nothing is linked, so
/// `otool -L` lists no private framework. Handles are opened once and never closed.
enum PrivateSymbol {
    static let displayServices = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    static let coreBrightness = "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
    static let multitouchSupport = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
    static let ioReport = "/usr/lib/libIOReport.dylib"
    /// Public framework, but the HID event-system client symbols it exports are not in the Swift headers.
    static let ioKit = "/System/Library/Frameworks/IOKit.framework/IOKit"

    private static let handles = Mutex<[String: UInt]>([:])
    private static let loadCount = Atomic<Int>(0)

    /// Calls of `load`, `handle` and `objcClass` since launch (spec 4.6 item 3: 0 with
    /// `sensors.undocumented` off).
    static var loads: Int { loadCount.load(ordering: .relaxed) }

    /// Opens `path` once and caches the handle. nil when the image cannot be loaded.
    static func handle(_ path: String) -> UnsafeMutableRawPointer? {
        loadCount.add(1, ordering: .relaxed)
        return openHandle(path)
    }

    /// The symbol cast to the C function type `T` (an `@convention(c)` type), or nil.
    static func load<T>(framework path: String, symbol: String, as type: T.Type) -> T? {
        loadCount.add(1, ordering: .relaxed)
        guard let handle = openHandle(path), let pointer = dlsym(handle, symbol) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }

    /// An Objective-C class from a private framework, after `dlopen`ing it. nil when either is missing.
    static func objcClass(framework path: String, name: String) -> NSObject.Type? {
        loadCount.add(1, ordering: .relaxed)
        guard openHandle(path) != nil else { return nil }
        return NSClassFromString(name) as? NSObject.Type
    }

    private static func openHandle(_ path: String) -> UnsafeMutableRawPointer? {
        if let cached = handles.withLock({ $0[path] }) {
            return UnsafeMutableRawPointer(bitPattern: cached)
        }
        guard let opened = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else { return nil }
        let bits = UInt(bitPattern: opened)
        handles.withLock { $0[path] = bits }
        return opened
    }
}

/// Calls an Objective-C method through `method(for:)` cast to a C function type, after checking
/// `responds(to:)` (SENSORS.md: never `perform(_:)` for BOOL or float returns).
enum ObjC {
    static func method<T>(_ object: NSObject, _ selector: String, as type: T.Type) -> (T, Selector)? {
        let sel = NSSelectorFromString(selector)
        guard object.responds(to: sel), let imp = object.method(for: sel) else { return nil }
        return (unsafeBitCast(imp, to: type), sel)
    }
}
