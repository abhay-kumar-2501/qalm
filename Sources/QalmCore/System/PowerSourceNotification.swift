import Foundation
import IOKit.ps

/// An `IOPSNotificationCreateRunLoopSource` on the main run loop whose lifetime is tied to this
/// object. Keep it alive for as long as you want `onChange`; releasing it removes the source.
///
/// The C callback's context is a retained box, never an unretained owner: the old pattern
/// (`Unmanaged.passUnretained(self)` with the source left on the main run loop) jumped into a
/// freed object on the next power-source notification after the owner went away, which crashed
/// test processes with signal 11 in whatever suite happened to be running.
public final class PowerSourceNotification: @unchecked Sendable {
    /// `onChange` is only ever called on the main thread (the source is on the main run loop).
    private final class Box: @unchecked Sendable {
        let onChange: @MainActor () -> Void
        init(_ onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }
    }

    /// Internal for tests: lets them check the source is invalidated on release.
    let source: CFRunLoopSource?
    private let box: Unmanaged<Box>

    /// Installs the source on the main run loop (common modes). `onChange` runs on the main thread.
    public init(_ onChange: @escaping @MainActor () -> Void) {
        let box = Unmanaged.passRetained(Box(onChange))
        self.box = box
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let box = Unmanaged<Box>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { box.onChange() }
        }, box.toOpaque())?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    deinit {
        // Invalidate is thread-safe and removes the source from every run loop, so no new callback
        // fires after this line. A callback already running on the main run loop may still hold
        // the box, so it is released on the main queue, after any such callback has returned.
        if let source { CFRunLoopSourceInvalidate(source) }
        let box = self.box
        if Thread.isMainThread {
            box.release()
        } else {
            DispatchQueue.main.async { box.release() }
        }
    }
}
