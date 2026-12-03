import Foundation

/// Ends the service process when qalm no longer holds a connection (qalm quit, crashed, or its
/// client went idle), which is the only way to give back the Metal memory (OD0 spike).
///
/// The exit waits `graceDelay` and happens only if no connection opened meanwhile: a call made
/// right after an idle unload then reaches a live process instead of a dying one.
public final class InferenceServiceLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var open = 0
    private var epoch: UInt64 = 0               // bumped on every new connection
    private let graceDelay: DispatchTimeInterval
    private let queue: DispatchQueue
    private let exitProcess: @Sendable () -> Void

    /// - Parameter exitProcess: the service passes `_exit(0)` (not `exit`: a generation may still
    ///   be running, and C++ static destructors must not run under it); tests record the call.
    public init(graceDelay: DispatchTimeInterval = .milliseconds(1_500),
                queue: DispatchQueue = .global(qos: .utility),
                exitProcess: @escaping @Sendable () -> Void) {
        self.graceDelay = graceDelay
        self.queue = queue
        self.exitProcess = exitProcess
    }

    public var openConnections: Int { lock.withLock { open } }

    public func connectionOpened() {
        lock.withLock {
            open += 1
            epoch &+= 1
        }
    }

    public func connectionClosed() {
        let marker: UInt64? = lock.withLock {
            open = max(0, open - 1)
            return open == 0 ? epoch : nil
        }
        guard let marker else { return }
        let exitProcess = self.exitProcess
        queue.asyncAfter(deadline: .now() + graceDelay) { [self] in
            let idle = lock.withLock { open == 0 && epoch == marker }
            if idle { exitProcess() }
        }
    }
}
