import AppKit
import SwiftUI

/// A one-time, non-modal notice (spec 3.6): the input-source conflict (2.3), the v2 "what
/// changed" notice (2.8), a quarantined probe (4.4), the readout fallback (8.3).
public struct Notice: Sendable, Identifiable {
    public struct Action: Sendable, Identifiable {
        public enum Role: Sendable { case primary, normal, cancel }
        public let id: String
        public let title: String
        public let role: Role
        public let run: @MainActor @Sendable () -> Void

        public init(id: String, title: String, role: Role = .normal, run: @escaping @MainActor @Sendable () -> Void = {}) {
            self.id = id
            self.title = title
            self.role = role
            self.run = run
        }
    }

    /// Stable key; showing a notice with the id of one on screen replaces it.
    public let id: String
    public let title: String
    public let message: String
    public let symbol: String
    public let urgency: ActivityUrgency
    /// At most 3. Every action also dismisses the notice.
    public let actions: [Action]

    /// The id of the "Dismiss" action the Island adds when a notice has no way to go away.
    public static let dismissActionID = "notice.dismiss"
    /// How long an informational notice (no actions of its own, not urgent) stays on the Island.
    public static let informationalSeconds: Double = 8
    /// The longest an urgent notice can hold the Island, so a forgotten one never freezes it.
    public static let urgentExpirySeconds: Double = 120

    /// Nothing to answer: it says something and goes away by itself.
    public var isInformational: Bool { actions.isEmpty && urgency != .urgent }

    /// A problem draws its icon in orange; anything else stays quiet (secondary).
    public var isProblem: Bool {
        urgency == .urgent || symbol.hasPrefix("exclamationmark") || symbol.hasPrefix("xmark")
    }

    /// The actions the Island shows: the notice's own, plus a default "Dismiss" when there are
    /// none (every notice must be dismissible) and for an urgent notice that has no cancel button.
    public var islandActions: [Action] {
        let dismiss = Action(id: Self.dismissActionID, title: "Dismiss", role: .cancel)
        if actions.isEmpty { return [dismiss] }
        if urgency == .urgent, actions.count < 3, !actions.contains(where: { $0.role == .cancel }) {
            return actions + [dismiss]
        }
        return actions
    }

    public init(id: String, title: String, message: String, symbol: String = "exclamationmark.triangle",
                urgency: ActivityUrgency = .normal, actions: [Action] = []) {
        self.id = id
        self.title = title
        self.message = message
        self.symbol = symbol
        self.urgency = urgency
        self.actions = Array(actions.prefix(3))
    }
}

/// `context.notices`.
@MainActor public protocol NoticePresenting: AnyObject {
    /// Shows the notice on the Island when it is on (as a `.notice` activity),
    /// otherwise in a small HUD panel at the top right of the main screen. Never steals focus.
    /// "Once" is the caller's job (a setting such as `hotkeys.inputSourceNoticeShown`).
    func show(_ notice: Notice)
    func dismiss(id: String)
    /// The role of the action `actionID` of the notice the Island shows as the activity
    /// `activityID` (the Island draws the primary one filled); nil when it is not one of them.
    /// Default: nil.
    func islandRole(ofAction actionID: String, activityID: String) -> Notice.Action.Role?
}

public extension NoticePresenting {
    func islandRole(ofAction actionID: String, activityID: String) -> Notice.Action.Role? { nil }
}

/// Records notices; shows nothing. For tests and previews.
@MainActor public final class RecordingNoticePresenter: NoticePresenting {
    public private(set) var shown: [Notice] = []
    public private(set) var dismissed: [String] = []
    public init() {}
    public func show(_ notice: Notice) { shown.append(notice) }
    public func dismiss(id: String) { dismissed.append(id) }

    /// Runs the action with `actionID` of the last notice with `id`, as a click would.
    public func click(_ actionID: String, in id: String) {
        shown.last { $0.id == id }?.actions.first { $0.id == actionID }?.run()
    }
}

/// Core's notice router. The Island counts as "on" while something observes the activity bus.
@MainActor public final class NoticeCenter: NoticePresenting {
    private let activities: any ActivityPosting
    private let islandIsListening: @MainActor () -> Bool
    private var panels: [String: FloatingPanel] = [:]
    /// The notices on the Island, by id.
    private var onIsland: [String: Notice] = [:]

    public init(activities: any ActivityPosting, islandIsListening: (@MainActor () -> Bool)? = nil) {
        self.activities = activities
        self.islandIsListening = islandIsListening ?? { [weak center = activities as? ActivityCenter] in
            (center?.observerCount ?? 0) > 0
        }
    }

    public func show(_ notice: Notice) {
        dismiss(id: notice.id)
        pruneIsland()
        if islandIsListening() {
            onIsland[notice.id] = notice
            activities.post(Self.activity(for: notice) { [weak self] in self?.dismiss(id: notice.id) })
        } else {
            showPanel(notice)
        }
    }

    public func dismiss(id: String) {
        if onIsland.removeValue(forKey: id) != nil { activities.end(id: Self.activityID(id)) }
        if let panel = panels.removeValue(forKey: id) {
            panel.onClose = nil
            panel.close()
        }
    }

    static func activityID(_ noticeID: String) -> String { "notice.\(noticeID)" }

    /// The ids of the notices on the Island now (those the bus ended or let expire are gone).
    var islandNoticeIDs: Set<String> {
        pruneIsland()
        return Set(onIsland.keys)
    }

    /// Forgets notices whose activity is no longer on the bus (ended or expired there).
    private func pruneIsland() {
        let live = Set(activities.current.map(\.id))
        onIsland = onIsland.filter { live.contains(Self.activityID($0.key)) }
    }

    public func islandRole(ofAction actionID: String, activityID: String) -> Notice.Action.Role? {
        pruneIsland()
        guard let notice = onIsland.values.first(where: { Self.activityID($0.id) == activityID }) else { return nil }
        return notice.islandActions.first(where: { $0.id == actionID })?.role
    }

    /// How long a notice lives on the Island: informational ones end by themselves after the
    /// arbiter's 8 s echo, urgent ones expire so they cannot hold the Island forever, and a
    /// notice with actions stays until it is answered.
    static func lifetime(of notice: Notice) -> ActivityLifetime {
        if notice.urgency == .urgent { return .transient(seconds: Notice.urgentExpirySeconds) }
        if notice.isInformational { return .transient(seconds: Notice.informationalSeconds) }
        return .ongoing
    }

    /// The Island form of a notice: a `.notice` activity whose actions dismiss it.
    static func activity(for notice: Notice, dismiss: @escaping @MainActor @Sendable () -> Void) -> Activity {
        Activity(id: activityID(notice.id), kind: .notice, lifetime: lifetime(of: notice), urgency: notice.urgency,
                 glyph: ActivityGlyph(symbol: notice.symbol, tint: notice.isProblem ? .caution : .muted), readout: .none,
                 title: notice.title, subtitle: notice.message,
                 actions: notice.islandActions.map { action in
                     ActivityAction(id: action.id, title: action.title, symbol: "") {
                         dismiss()
                         action.run()
                     }
                 })
    }

    /// Where a new panel goes: the top right, or just under the lowest panel already there
    /// (their real heights differ, so a fixed step would overlap them).
    static func stackedOrigin(in visible: CGRect, size: CGSize, below existingMinYs: [CGFloat]) -> CGPoint {
        let top = existingMinYs.min().map { $0 - 8 } ?? visible.maxY - 16
        return CGPoint(x: visible.maxX - size.width - 16, y: max(visible.minY, top - size.height))
    }

    private func showPanel(_ notice: Notice) {
        let panel = FloatingPanel(size: NSSize(width: 360, height: 140))
        panel.closesOnResignKey = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.followsSpaces = true       // a toast must be seen on whatever Space the user is on
        let id = notice.id
        panel.setContent(NoticeView(notice: notice) { [weak self] in self?.dismiss(id: id) })
        panel.onClose = { [weak self] in self?.panels.removeValue(forKey: id) }
        if let host = panel.hostingView {
            let fitting = host.fittingSize
            if fitting.height > 0 { panel.setContentSize(NSSize(width: 360, height: fitting.height)) }
        }
        if let visible = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(Self.stackedOrigin(in: visible, size: panel.frame.size,
                                                    below: panels.values.map { $0.frame.minY }))
        }
        panels[id] = panel
        panel.orderFrontRegardless()   // never key: the user's app keeps focus
    }
}

/// The notice panel's content: title, message, buttons, in the system font and colors.
struct NoticeView: View {
    let notice: Notice
    let dismiss: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: notice.symbol)
                    .foregroundStyle(notice.isProblem ? Color.orange : Color.secondary)
                Text(notice.title)
                    .font(.headline)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .accessibilityLabel("Close")
            }
            Text(notice.message).font(.body).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !notice.actions.isEmpty {
                HStack {
                    Spacer()
                    ForEach(notice.actions) { action in
                        Button(action.title) {
                            dismiss()
                            action.run()
                        }
                        .keyboardShortcut(action.role == .primary ? .defaultAction : nil)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}
