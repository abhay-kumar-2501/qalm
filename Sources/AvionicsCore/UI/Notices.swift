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
    /// Shows the notice on the Island when it is on (as an `ongoing` `.notice` activity),
    /// otherwise in a small HUD panel at the top right of the main screen. Never steals focus.
    /// "Once" is the caller's job (a setting such as `hotkeys.inputSourceNoticeShown`).
    func show(_ notice: Notice)
    func dismiss(id: String)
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
    private var onIsland: Set<String> = []

    public init(activities: any ActivityPosting, islandIsListening: (@MainActor () -> Bool)? = nil) {
        self.activities = activities
        self.islandIsListening = islandIsListening ?? { [weak center = activities as? ActivityCenter] in
            (center?.observerCount ?? 0) > 0
        }
    }

    public func show(_ notice: Notice) {
        dismiss(id: notice.id)
        if islandIsListening() {
            onIsland.insert(notice.id)
            activities.post(Self.activity(for: notice) { [weak self] in self?.dismiss(id: notice.id) })
        } else {
            showPanel(notice)
        }
    }

    public func dismiss(id: String) {
        if onIsland.remove(id) != nil { activities.end(id: Self.activityID(id)) }
        if let panel = panels.removeValue(forKey: id) {
            panel.onClose = nil
            panel.close()
        }
    }

    static func activityID(_ noticeID: String) -> String { "notice.\(noticeID)" }

    /// The Island form of a notice: an ongoing `.notice` activity whose actions dismiss it.
    static func activity(for notice: Notice, dismiss: @escaping @MainActor @Sendable () -> Void) -> Activity {
        Activity(id: activityID(notice.id), kind: .notice, lifetime: .ongoing, urgency: notice.urgency,
                 glyph: ActivityGlyph(symbol: notice.symbol, tint: .caution), readout: .none,
                 title: notice.title, subtitle: notice.message,
                 actions: notice.actions.map { action in
                     ActivityAction(id: action.id, title: action.title, symbol: "") {
                         dismiss()
                         action.run()
                     }
                 })
    }

    private func showPanel(_ notice: Notice) {
        let panel = FloatingPanel(size: NSSize(width: 360, height: 140))
        panel.closesOnResignKey = false
        panel.becomesKeyOnlyIfNeeded = true
        let id = notice.id
        panel.setContent(NoticeView(notice: notice) { [weak self] in self?.dismiss(id: id) }, chrome: .hud)
        panel.onClose = { [weak self] in self?.panels.removeValue(forKey: id) }
        if let host = panel.contentView?.subviews.last {
            let fitting = host.fittingSize
            if fitting.height > 0 { panel.setContentSize(NSSize(width: 360, height: fitting.height)) }
        }
        if let visible = NSScreen.main?.visibleFrame {
            let offset = CGFloat(panels.count) * (panel.frame.height + 8)
            panel.setFrameOrigin(NSPoint(x: visible.maxX - panel.frame.width - 16,
                                         y: visible.maxY - panel.frame.height - 16 - offset))
        }
        panels[id] = panel
        panel.orderFrontRegardless()   // never key: the user's app keeps focus
    }
}

/// The notice panel's content: title, message, buttons. Kept simple here; the lead's HUD pass
/// restyles it with the shared components.
struct NoticeView: View {
    let notice: Notice
    let dismiss: @MainActor () -> Void
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: notice.symbol).foregroundStyle(HUDColor.caution)
                Text(HUDFormat.label(notice.title))
                    .font(HUDFont.label).tracking(HUDFont.labelTracking)
                    .foregroundStyle(HUDColor.textPrimary)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(HUDColor.textTertiary)
                    .accessibilityLabel("Close")
            }
            Text(notice.message).font(HUDFont.prose).foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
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
        .padding(HUDMetrics.cardPadding + 4)
        .frame(width: 360)
    }
}
