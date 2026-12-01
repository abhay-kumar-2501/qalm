import AppKit
import QalmCore

/// Everything the dashboard writes to the pasteboard goes through this seam, so tests never touch
/// the user's real pasteboard (CONTRIBUTING.md). Writes happen only on an explicit user action.
@MainActor public protocol PasteboardWriting: AnyObject {
    func write(text: String)
    func write(png: Data)
}

/// The system pasteboard. Each write is marked as the app's own with `PasteboardGuard`, so
/// clipboard history records nothing for it (spec 7.7 item 4).
@MainActor public final class SystemPasteboardWriter: PasteboardWriting {
    private let guardian: PasteboardGuard
    private let pasteboard: NSPasteboard

    public init(guard guardian: PasteboardGuard, pasteboard: NSPasteboard = .general) {
        self.guardian = guardian
        self.pasteboard = pasteboard
    }

    public func write(text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        guardian.markOwnWrite(changeCount: pasteboard.changeCount)
    }

    public func write(png: Data) {
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        guardian.markOwnWrite(changeCount: pasteboard.changeCount)
    }
}
