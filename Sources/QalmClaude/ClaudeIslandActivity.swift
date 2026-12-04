import Foundation
import QalmCore

/// The chat panel's Island presence (spec 3.8). While the panel is on screen the `claude.chat`
/// surface is visible, so the Island does not echo Claude. When the panel closes during a run,
/// an ongoing "Claude is replying" activity appears; when the run finishes it becomes a 6 s
/// "Reply ready" (or "Reply failed" after an error), and a stop ends it. Nothing is posted otherwise.
@MainActor final class ClaudeIslandActivity {
    static let surface = "claude.chat"
    static let activityID = "claude.reply"
    static let readySeconds: Double = 6

    private let activities: any ActivityPosting
    private let open: @MainActor @Sendable () -> Void
    private let stop: @MainActor @Sendable () -> Void
    /// Whether the replying activity is up (only then does a run end post anything).
    private(set) var isReplying = false

    init(activities: any ActivityPosting, open: @escaping @MainActor @Sendable () -> Void,
         stop: @escaping @MainActor @Sendable () -> Void) {
        self.activities = activities
        self.open = open
        self.stop = stop
    }

    func panelShown() {
        activities.setSurface(Self.surface, of: .claude, visible: true)
        if isReplying {
            isReplying = false
            activities.end(id: Self.activityID)
        }
    }

    func panelClosed(isBusy: Bool) {
        activities.setSurface(Self.surface, of: .claude, visible: false)
        guard isBusy else { return }
        isReplying = true
        activities.post(Activity(
            id: Self.activityID, kind: .claude, lifetime: .ongoing,
            glyph: ActivityGlyph(symbol: "sparkle"), readout: .text("Replying"), title: "Claude is replying",
            actions: [ActivityAction(id: "open", title: "Open", symbol: "bubble.left", run: open),
                      ActivityAction(id: "stop", title: "Stop", symbol: "stop.fill", run: stop)]))
    }

    func runEnded(_ end: ChatModel.RunEnd) {
        guard isReplying else { return }
        isReplying = false
        switch end {
        case .replied:
            activities.post(Activity(
                id: Self.activityID, kind: .claude, lifetime: .transient(seconds: Self.readySeconds),
                glyph: ActivityGlyph(symbol: "sparkle"), readout: .text("Ready"), title: "Reply ready",
                actions: [ActivityAction(id: "open", title: "Open", symbol: "bubble.left", run: open)]))
        case .failed:
            // Without this the "Replying" activity would just vanish and the user would think the
            // answer was lost. The chat has the error text; Open takes the user there.
            activities.post(Activity(
                id: Self.activityID, kind: .claude, lifetime: .transient(seconds: Self.readySeconds),
                glyph: ActivityGlyph(symbol: "exclamationmark.triangle"), readout: .text("Failed"),
                title: "Reply failed",
                actions: [ActivityAction(id: "open", title: "Open", symbol: "bubble.left", run: open)]))
        case .stopped:
            activities.end(id: Self.activityID)
        }
    }

    /// Feature stop: the surface goes and any activity ends.
    func tearDown() {
        activities.setSurface(Self.surface, of: .claude, visible: false)
        if isReplying {
            isReplying = false
            activities.end(id: Self.activityID)
        }
    }
}
