import Foundation

/// Transport presses to the adapter's `send`: at most one send in flight. Presses that arrive
/// meanwhile coalesce per kind: transport presses replace each other, seeks replace each other
/// (the latest intent wins), and a seek never cancels a press or the reverse. Queued sends go in
/// arrival order when the one in flight finishes. Sends run off the main thread
/// (`IslandMediaCommandSending`).
@MainActor final class IslandCommandCoalescer {
    struct Press: Sendable, Equatable {
        var request: IslandMediaRequest
        /// The face it was pressed on, and the button (nil: a seek).
        var key: String
        var control: IslandMediaControl?
        /// A seek (no button) coalesces only with other seeks.
        var isSeek: Bool { control == nil }
    }

    private let sender: any IslandMediaCommandSending
    private(set) var inFlight: Press?
    /// At most one queued press and one queued seek, oldest first.
    private(set) var queue: [Press] = []
    /// Every send's result, in order.
    var onResult: (@MainActor (Press, IslandSendResult) -> Void)?

    /// Test hook: the work in flight (`IslandPendingWork`); nil in the app.
    private let work: IslandPendingWork?

    init(sender: any IslandMediaCommandSending, work: IslandPendingWork? = nil) {
        self.sender = sender
        self.work = work
    }

    func press(_ request: IslandMediaRequest, for key: String, control: IslandMediaControl?) {
        let new = Press(request: request, key: key, control: control)
        if let i = queue.firstIndex(where: { $0.isSeek == new.isSeek }) {
            queue[i] = new
        } else {
            queue.append(new)
        }
        if inFlight == nil { next() }
    }

    /// Drops what is queued (not the send in flight): the route failed, so nothing more goes to it.
    func cancelQueued() { queue.removeAll() }

    private func next() {
        guard !queue.isEmpty else { return }
        let press = queue.removeFirst()
        inFlight = press
        let sender = sender
        work.task { [weak self] in
            let result = await Self.send(sender, press.request)
            guard let self else { return }
            self.inFlight = nil
            self.onResult?(press, result)
            self.next()
        }
    }

    @concurrent nonisolated private static func send(_ sender: any IslandMediaCommandSending,
                                                     _ request: IslandMediaRequest) async -> IslandSendResult {
        await sender.send(request)
    }
}
