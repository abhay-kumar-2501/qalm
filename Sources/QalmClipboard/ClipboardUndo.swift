import Foundation
import Observation

/// Undo for delete (design spec 6.3): the row leaves the index at once, its blob stays until
/// the "Deleted · Undo ⌘Z" toast ends (4 s) or the panel closes. One delete is undoable at a
/// time; a second delete finalises the first. Owned by the panel model, dropped on close.
@MainActor @Observable final class ClipboardUndo {
    struct Pending: Equatable {
        var item: ClipboardItem
        var index: Int
    }

    static let window: Duration = .seconds(4)
    static let toastText = "Deleted · Undo ⌘Z"

    private(set) var pending: Pending?

    @ObservationIgnored private let store: ClipboardStore
    @ObservationIgnored private let window: Duration
    @ObservationIgnored private var expiry: Task<Void, Never>?

    init(store: ClipboardStore, window: Duration = ClipboardUndo.window) {
        self.store = store
        self.window = window
    }

    /// Removes the item from the index and starts the undo window. Returns the removed index.
    @discardableResult
    func delete(id: UUID) -> Int? {
        finalize()
        guard let removed = store.removeEntryKeepingBlobs(id: id) else { return nil }
        pending = Pending(item: removed.item, index: removed.index)
        expiry = Task { @MainActor [weak self, window] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled else { return }
            self?.finalize()
        }
        return removed.index
    }

    /// Restores the pending item. Returns it, or nil when there was nothing to undo.
    @discardableResult
    func undo() -> ClipboardItem? {
        guard let pending else { return nil }
        expiry?.cancel()
        expiry = nil
        self.pending = nil
        return store.restoreEntry(pending.item, at: pending.index) ? pending.item : nil
    }

    /// Ends the undo window: the blob is removed for good.
    func finalize() {
        expiry?.cancel()
        expiry = nil
        guard let pending else { return }
        self.pending = nil
        store.removeBlobs(of: pending.item)
    }
}
