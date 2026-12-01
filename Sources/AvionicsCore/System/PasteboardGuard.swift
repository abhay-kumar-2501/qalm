import Foundation

/// Lets features tell the clipboard monitor which pasteboard writes are Avionics' own.
///
/// Usage after writing: `context.pasteboardGuard.markOwnWrite(changeCount: NSPasteboard.general.changeCount)`.
/// (`clearContents()` and the write each bump the change count; mark the final value.)
@MainActor public final class PasteboardGuard {
    private var ownWrites: [Int] = []
    private static let remembered = 32
    private var suspensions = Set<UInt64>()
    private var nextSuspension: UInt64 = 0

    public init() {}

    /// Call immediately after writing; the monitor skips this change count.
    public func markOwnWrite(changeCount: Int) {
        ownWrites.append(changeCount)
        if ownWrites.count > Self.remembered { ownWrites.removeFirst(ownWrites.count - Self.remembered) }
    }

    public func isOwnWrite(changeCount: Int) -> Bool {
        ownWrites.contains(changeCount)
    }

    /// While any token is alive the monitor records nothing (selection fallback window).
    public func suspendRecording() -> ObservationToken {
        nextSuspension += 1
        let id = nextSuspension
        suspensions.insert(id)
        return ObservationToken { [weak self] in
            performOnMain { self?.suspensions.remove(id) }
        }
    }

    public var isRecordingSuspended: Bool { !suspensions.isEmpty }
}
