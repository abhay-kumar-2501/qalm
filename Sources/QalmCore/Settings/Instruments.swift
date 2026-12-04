import Foundation

/// "Show instruments": one switch for the live readouts, so someone who does not want any of them
/// can hide them all in one step and bring back exactly what they had. Covers Mac Stats, Sensors,
/// Trackpad Scale and the menu bar readout. The Island is a core feature and is never touched.
@MainActor public enum Instruments {
    /// The features the switch covers.
    public static let features: [FeatureID] = [.telemetry, .sensors, .scale]

    /// True while the instruments are hidden by the switch.
    public static let hiddenKey = SettingKey<Bool>("instruments.hidden", default: false)
    /// Each covered switch as it was before hiding, by setting name. Empty when nothing is saved.
    public static let savedKey = SettingKey<[String: Bool]>("instruments.saved", default: [:])

    private static var readoutKey: SettingKey<Bool> { .islandReadoutEnabled }

    /// Every on/off setting the switch owns.
    private static var switches: [SettingKey<Bool>] { features.map { SettingKey<Bool>.featureEnabled($0) } + [readoutKey] }

    public static func isShown(_ settings: any SettingsStoring) -> Bool {
        !settings.get(hiddenKey)
    }

    /// True while `setShown` is changing the switches itself, so the watcher ignores those writes.
    private static var applying = false

    /// A covered switch turned on by hand while hidden: the instruments count as shown again (a
    /// hidden state with something on would be a lie), and the saved set, which no longer describes
    /// anything to restore, is dropped. Called by the watcher.
    public static func reconcile(_ settings: any SettingsStoring) {
        guard !applying, settings.get(hiddenKey) else { return }
        guard switches.contains(where: { settings.get($0) }) else { return }
        settings.set(savedKey, [:])
        settings.set(hiddenKey, false)
    }

    /// Watches the covered switches for `reconcile`. Keep the tokens for the life of the app.
    public static func watch(_ settings: any SettingsStoring) -> [ObservationToken] {
        switches.map { key in settings.observe(key) { _ in reconcile(settings) } }
    }

    /// Hides (false) or restores (true). Hiding while already hidden changes nothing, so the saved
    /// state is never overwritten with the hidden one; restoring puts back each switch exactly as
    /// it was, then forgets the saved copy.
    public static func setShown(_ shown: Bool, settings: any SettingsStoring) {
        applying = true
        defer { applying = false }
        let hidden = settings.get(hiddenKey)
        if shown {
            guard hidden else { return }
            let saved = settings.get(savedKey)
            for key in switches {
                if let before = saved[key.name] { settings.set(key, before) }
            }
            settings.set(savedKey, [:])
            settings.set(hiddenKey, false)
        } else {
            guard !hidden else { return }
            settings.set(savedKey, Dictionary(uniqueKeysWithValues: switches.map { ($0.name, settings.get($0)) }))
            settings.set(hiddenKey, true)
            for key in switches { settings.set(key, false) }
        }
    }

    public static func toggle(settings: any SettingsStoring) {
        setShown(!isShown(settings), settings: settings)
    }

    /// The menu item and command bar title for the action the switch would take now.
    public static func actionTitle(settings: any SettingsStoring) -> String {
        isShown(settings) ? "Hide instruments" : "Show instruments"
    }
}

/// "Hide instruments" / "Show instruments" in the command bar. Typing `instruments`, `hide`, `show`,
/// `stats`, `sensors` or `scale` finds it; nothing for the empty query. Registered by the app shell.
@MainActor public final class InstrumentsCommandProvider: CommandProvider {
    public let id = "shell.instruments"
    public let feature: FeatureID = .launcher
    private let settings: any SettingsStoring

    public init(settings: any SettingsStoring) {
        self.settings = settings
    }

    static let keywords = ["instruments", "mac stats", "sensors", "trackpad scale", "menu bar readout"]

    public func item(for query: String) -> CommandItem? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard q.count >= 2 else { return nil }
        let title = Instruments.actionTitle(settings: settings)
        let words = Self.keywords + [title.lowercased(), "hide instruments", "show instruments"]
        guard words.contains(where: { $0.hasPrefix(q) }) else {
            guard let fuzzy = FuzzyMatcher.score(query: q, candidate: title)?.score else { return nil }
            return makeItem(title: title, score: 0.5 + 0.4 * min(max(fuzzy, 0), 1))
        }
        return makeItem(title: title, score: 0.95)
    }

    private func makeItem(title: String, score: Double) -> CommandItem {
        let settings = self.settings
        return CommandItem(
            id: "\(id):toggle", title: title,
            subtitle: "Mac Stats, Sensors, Trackpad Scale and the menu bar readout",
            icon: .symbol("gauge.with.dots.needle.67percent"), score: score,
            action: { context in
                context.host.hide()
                Instruments.toggle(settings: settings)
                return .dismiss
            })
    }

    public func results(for query: CommandQuery) -> AsyncStream<[CommandItem]> {
        let items = item(for: query.text).map { [$0] } ?? []
        return AsyncStream { continuation in
            continuation.yield(items)
            continuation.finish()
        }
    }
}
