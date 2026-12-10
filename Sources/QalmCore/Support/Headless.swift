import CoreGraphics
import Darwin
import QuartzCore
internal import QalmCoreObjC

/// Tests run on the user's own Mac, so no test may draw a window on the real screen or bring an
/// app to the front. In a test process (`QALM_HEADLESS=1`, which scripts/test.sh sets, or a test
/// runner such as xctest or swiftpm-testing-helper), QalmCoreObjC sets this up when the binary
/// loads, before any test runs: every `NSWindow` keeps its full AppKit state (ordered in,
/// `isVisible`, key, frame, and the `alphaValue` and `ignoresMouseEvents` the code set), but the
/// window server always gets alpha 0 and click-through, and `NSApp.activate` does nothing. It
/// covers every window, qalm's own panels and the system's alike, with no call needed at the
/// window's site. In the app it is off and nothing is changed.
public enum Headless {
    /// True in a test process (see the type's comment); always false in the app.
    public static var isActive: Bool { QalmHeadlessIsActive() }

    /// The window-server alpha of each of this process's on-screen windows, by window number,
    /// after pending drawing is committed. Tests use it to prove nothing is visible.
    @MainActor public static func onScreenWindowAlphas() -> [Int: Double] {
        CATransaction.flush()
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let pid = Int(getpid())
        var alphas: [Int: Double] = [:]
        for info in list where (info[kCGWindowOwnerPID as String] as? Int) == pid {
            guard let number = info[kCGWindowNumber as String] as? Int else { continue }
            alphas[number] = (info[kCGWindowAlpha as String] as? Double) ?? 1
        }
        return alphas
    }
}
