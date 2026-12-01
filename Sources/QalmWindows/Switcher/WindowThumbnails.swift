import CoreGraphics
import Foundation
import Observation
import ScreenCaptureKit

/// Thumbnails for the switcher's grid (design spec 4.4). Opt-in (`windows.thumbnails`, default
/// off) and only with Screen Recording granted. Owned by the open switcher: captures start when
/// the grid shows, run at most three at a time with the visible tiles first, are cancelled when
/// the panel closes, and are never written anywhere. Windows that are minimised or on another
/// Space have no window number and keep their position glyph.
@MainActor @Observable final class WindowThumbnailStore {
    /// Window number → 432 px wide image.
    var images: [UInt32: CGImage] = [:]
    init() {}
}

@MainActor final class WindowThumbnails {
    nonisolated static let width = 432
    nonisolated static let maxConcurrent = 3

    let store = WindowThumbnailStore()
    private var task: Task<Void, Never>?
    private var requested: Set<UInt32> = []

    /// Whether Screen Recording is granted. Checked before any capture so ScreenCaptureKit never
    /// raises the system permission prompt mid-switch; injectable for tests.
    private let preflight: @MainActor () -> Bool

    init(preflight: @escaping @MainActor () -> Bool = { CGPreflightScreenCaptureAccess() }) {
        self.preflight = preflight
    }

    /// True while a capture pass is queued or running.
    var isCapturing: Bool { task != nil }

    /// Captures the windows not captured yet, in the order given (visible tiles first). Does
    /// nothing without Screen Recording; the tiles keep their app-icon fallback.
    func load(_ windowNumbers: [UInt32]) {
        guard preflight() else { return }
        let wanted = Self.queue(windowNumbers, skipping: requested)
        guard !wanted.isEmpty else { return }
        requested.formUnion(wanted)
        let previous = task
        task = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            await Self.capture(wanted) { number, image in
                self?.store.images[number] = image
            }
        }
    }

    /// Stops every capture and drops every image.
    func cancel() {
        task?.cancel()
        task = nil
        requested = []
        store.images = [:]
    }

    /// The numbers still to capture, first occurrence order, without repeats.
    nonisolated static func queue(_ numbers: [UInt32], skipping done: Set<UInt32>) -> [UInt32] {
        var seen = done
        return numbers.filter { seen.insert($0).inserted }
    }

    /// Thumbnail height for a window, keeping its aspect at `width`.
    nonisolated static func height(for frame: CGRect, width: Int = width) -> Int {
        guard frame.width > 0 else { return width * 10 / 16 }
        return max(Int((CGFloat(width) * frame.height / frame.width).rounded()), 1)
    }

    /// An `SCWindow` handed to a capture task. ScreenCaptureKit's window objects are immutable
    /// descriptions; each is read by exactly one task.
    private struct WindowBox: @unchecked Sendable {
        let window: SCWindow
    }

    private nonisolated static func capture(_ numbers: [UInt32],
                                            deliver: @escaping @MainActor @Sendable (UInt32, CGImage) -> Void) async {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else {
            return
        }
        var byID: [UInt32: SCWindow] = [:]
        for window in content.windows { byID[window.windowID] = window }
        let windows = numbers.compactMap { byID[$0].map(WindowBox.init) }
        var next = 0
        await withTaskGroup(of: Void.self) { group in
            func addNext() {
                guard next < windows.count else { return }
                let box = windows[next]
                next += 1
                group.addTask {
                    guard !Task.isCancelled, let image = await captureOne(box) else { return }
                    await deliver(box.window.windowID, image)
                }
            }
            for _ in 0..<maxConcurrent { addNext() }
            while await group.next() != nil {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                addNext()
            }
        }
    }

    private nonisolated static func captureOne(_ box: WindowBox) async -> CGImage? {
        let window = box.window
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height(for: window.frame)
        config.showsCursor = false
        config.capturesAudio = false
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}
