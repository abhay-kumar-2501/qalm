import Foundation
import QalmCore
import UserNotifications

/// Posts a user notification. Injectable so tests never touch `UNUserNotificationCenter`.
@MainActor protocol IslandNotifying: AnyObject {
    func notify(title: String, body: String)
}

/// `UNUserNotificationCenter`, asking for permission on first use. Does nothing outside an app
/// bundle (tests, `swift run`), where the notification centre would raise.
@MainActor final class IslandSystemNotifier: IslandNotifying {
    private var askedForAuthorization = false

    func notify(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let ask = !askedForAuthorization
        askedForAuthorization = true
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            if ask { _ = try? await center.requestAuthorization(options: [.alert]) }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let request = UNNotificationRequest(identifier: "qalm.island.\(UUID().uuidString)", content: content, trigger: nil)
            try? await center.add(request)
        }
    }
}

/// The Ambient verbs (spec 10B.3): `ambient.alert` and `ambient.notify`, both benign.
@MainActor final class IslandAlerts {
    static let alertID = "ambient.alert"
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
                     return self.alert(text: params["text"]?.text ?? "", title: params["title"]?.text)
                 }),
            Verb(id: Self.notifyID, title: "Post a notification", feature: .island, parameters: Self.parameters,
                 effect: .benign,
                 describe: { params in "Posts the notification “\(params["text"]?.text ?? "")”." },
                 run: { [weak self] params, _ in
                     guard let self else { return .failed("feature is off") }
                     self.notifier.notify(title: params["title"]?.text ?? "qalm", body: params["text"]?.text ?? "")
                     return .done(nil)
                 }),
        ]
    }

    func alert(text: String, title: String?) -> VerbOutcome {
        guard !text.isEmpty else { return .failed("Text is required") }
        guard islandIsShowing() else {
            notifier.notify(title: title ?? "qalm", body: text)
            return .done("The Island is hidden, so the alert was posted as a notification.")
        }
        activities.post(Activity(id: Self.alertID, kind: .notice,
                                 lifetime: .transient(seconds: IslandConstants.alertSeconds),
                                 glyph: ActivityGlyph(symbol: "bell.fill", tint: .caution),
                                 readout: .text("ALERT"), title: title ?? "Alert", subtitle: text))
        return .done(nil)
    }
}
