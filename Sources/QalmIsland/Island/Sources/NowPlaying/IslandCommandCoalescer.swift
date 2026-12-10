import Foundation

/// Transport presses to the adapter's `send`: at most one send in flight. Presses that arrive
/// meanwhile replace each other (the latest intent wins) and go, once, when it finishes. Sends
/// run off the main thread (`IslandMediaCommandSending`).
@MainActor final class IslandCommandCoalescer {
    struct Press: Sendable, Equatable {
        var request: IslandMediaRequest
        /// The face it was pressed on, and the button (nil: a seek).
        var key: String
        var control: IslandMediaControl?
    }

    private let sender: any IslandMediaCommandSending
    private(set) var inFlight: Press?
    private(set) var pending: Press?
    /// Every send's result, in order.
    var onResult: (@MainActor (Press, Bool) -> Void)?

    init(sender: any IslandMediaCommandSending) { self.sender = sender }

    func press(_ request: IslandMediaRequest, for key: String, control: IslandMediaControl?) {
        pending = Press(request: request, key: key, control: control)
        if inFlight == nil { next() }
    }

    private func next() {
        guard let press = pending else { return }
        pending = nil
        inFlight = press
        let sender = sender
        Task { [weak self] in
            let ok = await Self.send(sender, press.request)
            guard let self else { return }
            self.inFlight = nil
            self.onResult?(press, ok)
            self.next()
        }
    }

    @concurrent nonisolated private static func send(_ sender: any IslandMediaCommandSending,
                                                     _ request: IslandMediaRequest) async -> Bool {
        await sender.send(request)
    }
}
