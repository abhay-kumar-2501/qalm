import Foundation
import QalmCore
import UserNotifications

/// Posts a user notification. Injectable so tests never touch `UNUserNotificationCenter`.
@MainActor protocol IslandNotifying: AnyObject {
    /// True when the notification was handed to the system; false when qalm may not post one
    /// (not authorized, or no app bundle).
    func deliver(title: String, body: String) async -> Bool
    /// Fire and forget, for callers that have no use for the answer.
    func notify(title: String, body: String)
}

extension IslandNotifying {
    func notify(title: String, body: String) {
        Task { @MainActor in _ = await deliver(title: title, body: body) }
    }
}

/// `UNUserNotificationCenter`. It never asks for permission by itself: a prompt in the middle of
/// an automation run is a surprise, so the ask belongs in onboarding (`requestAuthorization()`),
/// and until the user has allowed notifications `deliver` reports a failure instead of staying
/// silent. Does nothing outside an app bundle (tests, `swift run`), where the notification
/// center would raise.
@MainActor final class IslandSystemNotifier: IslandNotifying {
    /// The one place permission is asked; call it from onboarding or a settings button.
    @discardableResult
    func requestAuthorization() async -> Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
    }

    func deliver(title: String, body: String) async -> Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }
        let center = UNUserNotificationCenter.current()
        guard Self.allowsPosting(await center.notificationSettings().authorizationStatus) else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: "qalm.island.\(UUID().uuidString)", content: content, trigger: nil)
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }

    static func allowsPosting(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }
    }
}

/// The Ambient verbs (spec 10B.3): `ambient.alert` and `ambient.notify`, both benign.
@MainActor final class IslandAlerts {
    /// The prefix of every alert's ID: each alert gets its own (`ambient.alert.<uuid>`), so two
    /// alerts in a row never overwrite each other.
    static let alertID = "ambient.alert"
    static let notificationsOffMessage = "Notifications are off for qalm. Turn them on in System Settings > Notifications."
    static let notifyID = "ambient.notify"

    private let activities: any ActivityPosting
    private let notifier: any IslandNotifying
    /// Whether the Island is on screen to show an alert; otherwise the alert becomes a notification.
    var islandIsShowing: @MainActor () -> Bool

    init(activities: any ActivityPosting, notifier: any IslandNotifying, islandIsShowing: @escaping @MainActor () -> Bool) {
        self.activities = activities
        self.notifier = notifier
        self.islandIsShowing = islandIsShowing
    }

    static let parameters = [
        VerbParameter(name: "text", title: "Text", kind: .text),
        VerbParameter(name: "title", title: "Title", kind: .text, isRequired: false),
    ]

    func verbs() -> [Verb] {
        [
            Verb(id: Self.alertID, title: "Show an Island alert", feature: .island, parameters: Self.parameters,
                 effect: .benign,
                 describe: { params in
                     "Shows “\(params["text"]?.text ?? "")” on the Island for \(Int(IslandConstants.alertSeconds)) seconds."
                 },
                 run: { [weak self] params, _ in
                     guard let self else { return .failed("feature is off") }
                     return await self.alert(text: params["text"]?.text ?? "", title: params["title"]?.text)
                 }),
            Verb(id: Self.notifyID, title: "Post a notification", feature: .island, parameters: Self.parameters,
                 effect: .benign,
                 describe: { params in "Posts the notification “\(params["text"]?.text ?? "")”." },
                 run: { [weak self] params, _ in
                     guard let self else { return .failed("feature is off") }
                     let text = params["text"]?.text ?? ""
                     guard !text.isEmpty else { return .failed("Text is required") }
                     let posted = await self.notifier.deliver(title: params["title"]?.text ?? "qalm", body: text)
                     return posted ? .done(nil) : .failed(Self.notificationsOffMessage)
                 }),
        ]
    }

    /// The wings hold 8 characters (`ActivityReadout.text`); the full text is the subtitle.
    static func readoutText(_ text: String) -> String {
        text.count <= 8 ? text : String(text.prefix(7)) + "…"
    }

    func alert(text: String, title: String?) async -> VerbOutcome {
        guard !text.isEmpty else { return .failed("Text is required") }
        guard islandIsShowing() else {
            guard await notifier.deliver(title: title ?? "qalm", body: text) else { return .failed(Self.notificationsOffMessage) }
            return .done("The Island is hidden, so the alert was posted as a notification.")
        }
        activities.post(Activity(id: "\(Self.alertID).\(UUID().uuidString)", kind: .notice,
                                 lifetime: .transient(seconds: IslandConstants.alertSeconds),
                                 glyph: ActivityGlyph(symbol: "bell.fill", tint: .caution),
                                 readout: .text(Self.readoutText(text)), title: title ?? "Alert", subtitle: text))
        return .done(nil)
    }
}
