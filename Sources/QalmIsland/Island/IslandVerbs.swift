import Foundation
import QalmCore
import UserNotifications

/// Whether qalm may post notifications.
enum IslandNotificationAccess: Sendable, Equatable {
    case allowed
    /// macOS has not asked the user yet.
    case notAsked
    /// The user said no, or turned them off (or there is no app bundle to post from).
    case denied
}

/// Posts a user notification. Injectable so tests never touch `UNUserNotificationCenter`.
@MainActor protocol IslandNotifying: AnyObject {
    func access() async -> IslandNotificationAccess
    /// Shows macOS's permission prompt; true when allowed. Only for an action the user started.
    func requestAccess() async -> Bool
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

/// `UNUserNotificationCenter`. Permission is asked only for an action the user started
/// (`IslandAlerts.post`), never from an automatic event in the middle of something else; until
/// then `deliver` reports a failure instead of staying silent. Onboarding may ask earlier. Does
/// nothing outside an app bundle (tests, `swift run`), where the notification center would raise.
@MainActor final class IslandSystemNotifier: IslandNotifying {
    func access() async -> IslandNotificationAccess {
        guard Bundle.main.bundleIdentifier != nil else { return .denied }
        return Self.access(for: await UNUserNotificationCenter.current().notificationSettings().authorizationStatus)
    }

    @discardableResult
    func requestAccess() async -> Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false
    }

    static func access(for status: UNAuthorizationStatus) -> IslandNotificationAccess {
        switch status {
        case .authorized, .provisional, .ephemeral: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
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
    static let notificationsNotAskedMessage = "qalm hasn't been allowed to post notifications yet. Run this action yourself once to allow them."
    static let notificationFailedMessage = "macOS did not post the notification."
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
                 run: { [weak self] params, context in
                     guard let self else { return .failed("feature is off") }
                     return await self.alert(text: params["text"]?.text ?? "", title: params["title"]?.text,
                                             initiator: context.initiator)
                 }),
            Verb(id: Self.notifyID, title: "Post a notification", feature: .island, parameters: Self.parameters,
                 effect: .benign,
                 describe: { params in "Posts the notification “\(params["text"]?.text ?? "")”." },
                 run: { [weak self] params, context in
                     guard let self else { return .failed("feature is off") }
                     let text = params["text"]?.text ?? ""
                     guard !text.isEmpty else { return .failed("Text is required") }
                     if let failure = await self.post(title: params["title"]?.text ?? "qalm", body: text,
                                                      initiator: context.initiator) {
                         return .failed(failure)
                     }
                     return .done(nil)
                 }),
        ]
    }

    /// The wings hold 8 characters (`ActivityReadout.text`); the full text is the subtitle.
    static func readoutText(_ text: String) -> String {
        text.count <= 8 ? text : String(text.prefix(7)) + "…"
    }

    /// Posts a notification; nil when posted, else why not. macOS's permission prompt appears
    /// only when the user started the action (D18): an automation or Autopilot run never pops it
    /// up mid-event, and is told notifications are not set up yet instead.
    func post(title: String, body: String, initiator: Initiator) async -> String? {
        var access = await notifier.access()
        if access == .notAsked, initiator == .user {
            access = await notifier.requestAccess() ? .allowed : .denied
        }
        switch access {
        case .denied: return Self.notificationsOffMessage
        case .notAsked: return Self.notificationsNotAskedMessage
        case .allowed: return await notifier.deliver(title: title, body: body) ? nil : Self.notificationFailedMessage
        }
    }

    func alert(text: String, title: String?, initiator: Initiator = .user) async -> VerbOutcome {
        guard !text.isEmpty else { return .failed("Text is required") }
        guard islandIsShowing() else {
            if let failure = await post(title: title ?? "qalm", body: text, initiator: initiator) { return .failed(failure) }
            return .done("The Island is hidden, so the alert was posted as a notification.")
        }
        activities.post(Activity(id: "\(Self.alertID).\(UUID().uuidString)", kind: .notice,
                                 lifetime: .transient(seconds: IslandConstants.alertSeconds),
                                 glyph: ActivityGlyph(symbol: "bell.fill", tint: .caution),
                                 readout: .text(Self.readoutText(text)), title: title ?? "Alert", subtitle: text))
        return .done(nil)
    }
}
