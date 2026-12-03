import AppKit
import ApplicationServices
import QalmCore

/// The text the user selected in another app, and how to replace it.
struct CapturedSelection {
    enum Source: Equatable { case accessibility, copyFallback, clipboard }
    var text: String
    var source: Source
    /// The focused element the text came from, when read through Accessibility.
    var element: AXUIElement?
    var targetApp: NSRunningApplication?
}

enum SelectionFailure: Error, Equatable {
    case accessibilityNotGranted
    /// AX gave nothing and the ⌘C fallback is off.
    case nothingSelectedFallbackOff
    /// AX gave nothing and the ⌘C fallback did not produce text.
    case fallbackFailed(String)
}

@MainActor enum SelectionReader {
    /// Reads `kAXSelectedTextAttribute` from the system-wide focused element; if that fails and
    /// `copyFallback` is on, tries ⌘C with the pasteboard snapshotted and restored.
    static func capture(copyFallback: Bool, context: AppContext) async -> Result<CapturedSelection, SelectionFailure> {
        let app = NSWorkspace.shared.frontmostApplication
        guard AXIsProcessTrusted() else { return .failure(.accessibilityNotGranted) }
        if let (text, element) = readAX(), !text.isEmpty {
            return .success(CapturedSelection(text: text, source: .accessibility, element: element, targetApp: app))
        }
        guard copyFallback else { return .failure(.nothingSelectedFallbackOff) }
        switch await CopyFallback.run(context: context) {
        case .success(let text):
            return .success(CapturedSelection(text: text, source: .copyFallback, element: focusedElement(), targetApp: app))
        case .failure(let reason):
            return .failure(.fallbackFailed(reason.message))
        }
    }

    static func focusedElement() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func readAX() -> (String, AXUIElement)? {
        guard let element = focusedElement() else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
              let text = value as? String else { return nil }
        return (text, element)
    }

    /// Current clipboard text, read without writing (the change count does not move).
    static func clipboardText() -> String? {
        let pasteboard = NSPasteboard.general
        let types = (pasteboard.types ?? []).map(\.rawValue)
        if types.contains(where: ReadClipboardTool.refusedTypes.contains) { return nil }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return nil }
        return text
    }

    enum ReplaceResult: Equatable { case replacedInPlace, pasted, failed(String) }

    /// Sets `kAXSelectedTextAttribute` when it is settable; otherwise writes the pasteboard
    /// (marked as qalm' own write) and posts ⌘V. Call only from a user click, after qalm' panel
    /// has been closed so the target app's window is key again.
    static func replace(_ selection: CapturedSelection, with text: String, context: AppContext) async -> ReplaceResult {
        if let element = selection.element {
            var settable = DarwinBoolean(false)
            if AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
               settable.boolValue,
               AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success {
                return .replacedInPlace
            }
        }
        selection.targetApp?.activate()
        PasteboardWriter.write(text, guard: context.pasteboardGuard)
        try? await Task.sleep(for: .milliseconds(80))
        do {
            try context.keystrokes.post(.paste)
            return .pasted
        } catch KeystrokeError.accessibilityNotGranted {
            return .failed("The result is on the clipboard. Grant Accessibility to paste it automatically.")
        } catch {
            return .failed("The result is on the clipboard; paste it with ⌘V.")
        }
    }
}

/// The ⌘C selection fallback (`claude.copyFallback`, default off). Snapshots every item and type
/// on the general pasteboard, posts ⌘C, waits up to 300 ms, reads the string, then restores the
/// snapshot and marks the restore as qalm' own write. Clipboard recording is suspended throughout.
@MainActor enum CopyFallback {
    static let maxSnapshotBytes = 20 * 1024 * 1024
    static let promiseTypes: Set<String> = ["com.apple.NSFilePromiseItemMetaData", "com.apple.pasteboard.promised-file-url",
                                            "com.apple.pasteboard.promised-file-content-type", "NSPromiseContentsPboardType"]

    enum Failure: Error, Equatable {
        case tooLarge, filePromise, accessibilityNotGranted, noChange, noText
        var message: String {
            switch self {
            case .tooLarge: return "The clipboard holds more than 20 MB, so the copy fallback was skipped."
            case .filePromise: return "The clipboard holds file promises, so the copy fallback was skipped."
            case .accessibilityNotGranted: return "Accessibility permission is needed to copy the selection."
            case .noChange: return "Copying the selection did not work in this app."
            case .noText: return "The copied selection contains no text."
            }
        }
    }

    typealias Snapshot = [[(NSPasteboard.PasteboardType, Data)]]

    static func snapshot(_ pasteboard: NSPasteboard) -> Result<Snapshot, Failure> {
        var total = 0
        var items: Snapshot = []
        for item in pasteboard.pasteboardItems ?? [] {
            var entries: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                if promiseTypes.contains(type.rawValue) { return .failure(.filePromise) }
                guard let data = item.data(forType: type) else { continue }
                total += data.count
                if total > maxSnapshotBytes { return .failure(.tooLarge) }
                entries.append((type, data))
            }
            items.append(entries)
        }
        return .success(items)
    }

    static func restore(_ snapshot: Snapshot, to pasteboard: NSPasteboard, guard pasteboardGuard: PasteboardGuard) {
        let items: [NSPasteboardItem] = snapshot.map { entries in
            let item = NSPasteboardItem()
            for (type, data) in entries { item.setData(data, forType: type) }
            return item
        }
        // The user's own earlier content, put back faithfully: not local-only (that would end its
        // Universal Clipboard hand-off), but transient and auto-generated so managers do not record
        // a duplicate of something they already hold.
        pasteboardGuard.markOwnWrite(changeCount: LocalPasteboard.write(items: items, to: pasteboard,
                                                                         options: [.transient, .autoGenerated]))
    }

    static func run(context: AppContext, pasteboard: NSPasteboard = .general) async -> Result<String, Failure> {
        let token = context.pasteboardGuard.suspendRecording()
        defer { token.cancel() }
        let saved: Snapshot
        switch snapshot(pasteboard) {
        case .success(let s): saved = s
        case .failure(let f): return .failure(f)
        }
        let before = pasteboard.changeCount
        do { try context.keystrokes.post(.copy) } catch { return .failure(.accessibilityNotGranted) }
        let deadline = ContinuousClock.now + .milliseconds(300)
        while pasteboard.changeCount == before, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard pasteboard.changeCount != before else { return .failure(.noChange) }
        let text = pasteboard.string(forType: .string)
        restore(saved, to: pasteboard, guard: context.pasteboardGuard)
        guard let text, !text.isEmpty else { return .failure(.noText) }
        return .success(text)
    }
}
