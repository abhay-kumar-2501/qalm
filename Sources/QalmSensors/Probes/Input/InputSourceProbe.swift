import Carbon
import Foundation
import QalmCore

/// The selected keyboard input source from Text Input Sources (class P). Event-driven through the
/// distributed notification `kTISNotifySelectedKeyboardInputSourceChanged`.
///
/// TIS is read on the main thread: it worked from a background queue in a command-line test, but
/// HIToolbox has asserted the main queue in GUI processes on recent macOS. The first read costs
/// about 80 ms (TSM start-up), so `discover()` pays it and `sample()` stays under 0.1 ms.
final class InputSourceProbe: SensorProbe, @unchecked Sendable {
    static let id = "input.source"
    static let isUndocumented = false
    static let title = "Keyboard input source (Text Input Sources)"
    static let metricIDs: [MetricID] = ["input.source"]

    static func readName() -> String? {
        InputMainThread.run {
            guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
                  let pointer = TISGetInputSourceProperty(source, kTISPropertyLocalizedName) else { return nil }
            return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
        }
    }

    func discover() -> [MetricDescriptor] {
        guard Self.readName() != nil else { return [] }
        return [.leaf("input.source", "Input source", short: "KEYS", unit: .none,
                      source: .publicAPI("TISCopyCurrentKeyboardInputSource"), maxDemand: .event)]
    }

    func sample() -> [MetricReading] {
        guard let name = Self.readName() else { return [] }
        return [.text("input.source", name)]
    }

    // MARK: Events

    private var observer: (any NSObjectProtocol)?

    var hasEvents: Bool { true }

    func startEvents(_ emit: @escaping @Sendable ([MetricReading]) -> Void) {
        stopEvents()
        // Delivered on the main queue, where TIS is read directly.
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main) { _ in
            if let name = Self.readName() { emit([.text("input.source", name)]) }
        }
    }

    func stopEvents() {
        if let observer {
            DistributedNotificationCenter.default().removeObserver(observer)
            self.observer = nil
        }
    }
}

/// Main-thread hop for HIToolbox reads (inline when already on the main thread, as in unit tests).
enum InputMainThread {
    static func run<T: Sendable>(_ body: @MainActor () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(body) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
    }
}
