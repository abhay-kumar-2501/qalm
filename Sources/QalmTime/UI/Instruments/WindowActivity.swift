import AppKit
import SwiftUI

private struct WindowActivityKey: EnvironmentKey {
    static let defaultValue = true
}

private struct LowPowerModeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the hosting window is on screen and not fully covered (`occlusionState`
    /// contains `.visible`), the panel is open and the screen is awake and unlocked. Layer
    /// animations exist only while it is true (design spec 0.4).
    var windowActivity: Bool {
        get { self[WindowActivityKey.self] }
        set { self[WindowActivityKey.self] = newValue }
    }

    /// Low Power Mode: hands step once per second instead of sweeping.
    var lowPowerMode: Bool {
        get { self[LowPowerModeKey.self] }
        set { self[LowPowerModeKey.self] = newValue }
    }
}

/// Watches one window's visibility through `NSWindow.didChangeOcclusionStateNotification`
/// (a notification, no timer) and reports whether its content is visible.
@MainActor final class WindowActivityMonitor {
    private weak var window: NSWindow?
    nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []
    private let onChange: @MainActor (Bool) -> Void
    private(set) var isVisible: Bool

    init(window: NSWindow, onChange: @escaping @MainActor (Bool) -> Void) {
        self.window = window
        self.onChange = onChange
        isVisible = Self.visible(window)
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    /// Re-reads the window's state (also call after showing or hiding it).
    func refresh() {
        let now = window.map(Self.visible) ?? false
        guard now != isVisible else { return }
        isVisible = now
        onChange(now)
    }

    func cancel() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    static func visible(_ window: NSWindow) -> Bool {
        window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}
