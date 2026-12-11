import CoreMediaIO
import Foundation
import Testing
@testable import QalmCore

/// Records the thread of every registration and removal, and which listeners are live.
private final class RecordingRegistrar: CameraListenerRegistering, @unchecked Sendable {
    private let lock = NSLock()
    private var _adds = 0, _removes = 0, _onMain = 0, _live = 0
    private var listener: CMIOObjectPropertyListenerBlock?
    let events: AsyncStream<String>
    private let signal: AsyncStream<String>.Continuation

    init() { (events, signal) = AsyncStream<String>.makeStream() }

    var adds: Int { lock.withLock { _adds } }
    var removes: Int { lock.withLock { _removes } }
    var callsOnMain: Int { lock.withLock { _onMain } }
    var live: Int { lock.withLock { _live } }

    func add(on queue: DispatchQueue, _ listener: @escaping CMIOObjectPropertyListenerBlock) -> Bool {
        lock.withLock {
            _adds += 1; _live += 1
            if Thread.isMainThread { _onMain += 1 }
            self.listener = listener
        }
        signal.yield("add")
        return true
    }

    func remove(on queue: DispatchQueue, _ listener: @escaping CMIOObjectPropertyListenerBlock) {
        lock.withLock {
            _removes += 1; _live -= 1
            if Thread.isMainThread { _onMain += 1 }
        }
        signal.yield("remove")
    }

    /// The system reports a device list change.
    func deviceListChanged() {
        let block = lock.withLock { listener }
        var address = CMIOObjectPropertyAddress()
        block?(CMIOObjectID(kCMIOObjectSystemObject), &address)
    }
}

@MainActor @Suite struct HardwareCameraListenerTests {
    private func monitor(_ registrar: RecordingRegistrar) -> HardwareChangeMonitor {
        HardwareChangeMonitor(notificationCenter: NotificationCenter(), coalesce: .milliseconds(1), watchCameras: true,
                              displaySnapshot: { [] }, isAsleep: { false }, workspaceCenter: NotificationCenter(),
                              cameraRegistrar: registrar)
    }

    @Test func theCameraListenerIsAddedAndRemovedOffTheMainThread() async {
        let registrar = RecordingRegistrar()
        let monitor = monitor(registrar)
        let token = monitor.observe { _ in }
        var events = registrar.events.makeAsyncIterator()
        #expect(await events.next() == "add")
        token.cancel()
        // The token's cancel hops to the main actor; wait for the removal itself.
        #expect(await events.next() == "remove")
        #expect(registrar.adds == 1 && registrar.removes == 1)
        #expect(registrar.live == 0)
        #expect(registrar.callsOnMain == 0)
    }

    @Test func removingRightAfterObservingNeverLeavesAListener() async {
        let registrar = RecordingRegistrar()
        let monitor = monitor(registrar)
        for _ in 0..<20 {
            monitor.observe { _ in }.cancel()
        }
        // Each install queued an add and each uninstall a remove, in order; drain the queue.
        var events = registrar.events.makeAsyncIterator()
        for _ in 0..<40 { _ = await events.next() }
        #expect(registrar.adds == 20 && registrar.removes == 20)
        #expect(registrar.live == 0)
        #expect(registrar.callsOnMain == 0)
    }

    @Test func aCameraChangeStillReachesTheObserver() async {
        let registrar = RecordingRegistrar()
        let monitor = monitor(registrar)
        let changes = AsyncStream<Set<HardwareChange>>.makeStream()
        let token = monitor.observe { changes.continuation.yield($0) }
        var events = registrar.events.makeAsyncIterator()
        await events.next()
        registrar.deviceListChanged()
        var received = changes.stream.makeAsyncIterator()
        #expect(await received.next() == [.cameras])
        token.cancel()
    }
}
