import Foundation

/// The one place qalm runs `NSAppleScript`: on a single serial background queue (it is not
/// thread safe), never on the main thread, where an Apple Event that waits for an app to launch
/// or for the Automation prompt froze every qalm window.
///
/// Each script is wrapped in `with timeout of N seconds`, so a stuck target app ends with error
/// -1712. Cancelling the calling task (Stop in chat) returns `.cancelled` at once; the script
/// itself cannot be interrupted and finishes or times out on the lane.
///
/// Autopilot's `AppleScriptService` (QalmAutopilotTools) can move onto this lane; QalmControl
/// runs its scripts in an `osascript` child process instead, which can be killed outright.
public enum AppleScriptLane {
    public enum Outcome: Equatable, Sendable { case succeeded(String?), couldNotCompile, failed(Int), cancelled }

    /// AppleScript's "timed out" error.
    public static let timeoutErrorNumber = -1712
    public static let defaultTimeout = 30

    private static let queue = DispatchQueue(label: "dev.qalm.applescript", qos: .userInitiated)

    /// `source` inside `with timeout of timeout seconds … end timeout`.
    public static func wrapped(_ source: String, timeout: Int) -> String {
        "with timeout of \(max(1, timeout)) seconds\n\(source)\nend timeout"
    }

    public static func run(_ source: String, timeout: Int = defaultTimeout) async -> Outcome {
        await run(source, timeout: timeout, execute: executeScript)
    }

    /// Compiles and runs `script` with `NSAppleScript`. Only ever called on the lane.
    private static func executeScript(_ script: String) -> Outcome {
        guard let compiled = NSAppleScript(source: script) else { return .couldNotCompile }
        var errorInfo: NSDictionary?
        let descriptor = compiled.executeAndReturnError(&errorInfo)
        if let errorInfo { return .failed(errorInfo[NSAppleScript.errorNumber] as? Int ?? 0) }
        return .succeeded(descriptor.stringValue)
    }

    /// `execute` runs the wrapped script on the lane; tests pass their own so that the cancel and
    /// lane logic is checked without a real Apple Event (which needs a GUI session and can trap on a loaded runner).
    static func run(_ source: String, timeout: Int = defaultTimeout, execute: @escaping @Sendable (String) -> Outcome) async -> Outcome {
        let once = Once()
        let script = wrapped(source, timeout: timeout)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
                once.set(continuation)
                if Task.isCancelled { once.resume(.cancelled); return }
                queue.async {
                    if once.isDone { return }   // cancelled before it started: do not run it
                    once.resume(execute(script))
                }
            }
        } onCancel: {
            once.resume(.cancelled)
        }
    }

    /// Runs `body` on the lane, for a caller that needs more of a script's result than its string
    /// value (a list, raw data). `body` compiles and runs its own `NSAppleScript` (wrap the source
    /// with `wrapped(_:timeout:)`) and returns only Sendable values: descriptors never leave the lane.
    public static func perform<Value: Sendable>(_ body: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value, Never>) in
            queue.async { continuation.resume(returning: body()) }
        }
    }

    /// Whether code on the lane runs on the main thread (tests check that it does not).
    public static func runsOnMainThread() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: Thread.isMainThread) }
        }
    }

    /// Resumes the continuation exactly once, from whichever side gets there first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Outcome, Never>?
        private var done = false
        private var early: Outcome?

        var isDone: Bool { lock.withLock { done } }

        func set(_ continuation: CheckedContinuation<Outcome, Never>) {
            let resumeNow: Outcome? = lock.withLock {
                if let early { done = true; return early }
                self.continuation = continuation
                return nil
            }
            if let resumeNow { continuation.resume(returning: resumeNow) }
        }

        func resume(_ outcome: Outcome) {
            let target: CheckedContinuation<Outcome, Never>? = lock.withLock {
                if done { return nil }
                guard let continuation else {
                    if early == nil { early = outcome }   // cancelled before the continuation existed
                    return nil
                }
                done = true
                self.continuation = nil
                return continuation
            }
            target?.resume(returning: outcome)
        }
    }
}
