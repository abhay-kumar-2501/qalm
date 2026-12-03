import Foundation
import QalmCore

/// `media.nowPlaying.<bundle id>`: ongoing while an app plays sound ("Spotify · Playing",
/// "Safari · Playing audio"). No track names: the only input is `audio.clients`, which the audio
/// probe keeps current from CoreAudio's public `kAudioProcessPropertyIsRunningOutput` listeners
/// (no MediaRemote, no private API, no Apple events, no timer of its own).
///
/// An app counts once its output has run for `debounceSeconds` without a break, so alert sounds
/// and clicks never show. Apps that also record (a call: the microphone already shows) and qalm
/// itself are left out. One one-shot is pending only while an app has just started playing.
@MainActor final class IslandMediaSource: IslandActivitySource {
    nonisolated static let clients: MetricID = "audio.clients"
    nonisolated static let idPrefix = "media.nowPlaying"
    /// Output must run this long, unbroken, before the Island shows it.
    nonisolated static let debounceSeconds: Double = 2

    /// Players whose sound is the point: "Playing". Any other app reads "Playing audio".
    nonisolated static let players: Set<String> = [
        "com.apple.Music", "com.apple.podcasts", "com.apple.TV", "com.apple.QuickTimePlayerX",
        "com.spotify.client", "org.videolan.vlc", "com.colliderli.iina", "com.tidal.desktop",
        "com.amazon.music", "com.deezer.deezer-desktop", "com.apple.iBooksX", "com.apple.Audible",
    ]

    /// The app shown, if any.
    private(set) var shownBundleID: String?
    /// Apps playing since the pending one-shot was armed (each must still play when it fires).
    private var pendingSet: Set<String> = []
    private var pendingToken: ObservationToken?

    /// Pending debounce one-shots (0 or 1), for the budget tests and Diagnostics.
    var pendingOneShots: Int { pendingToken == nil ? 0 : 1 }

    override var metrics: (event: Set<MetricID>, passive: Set<MetricID>) { ([Self.clients], []) }

    /// The activity ID for an app.
    nonisolated static func activityID(bundleID: String) -> String { "\(idPrefix).\(bundleID)" }

    /// The bundle ID an activity of this source carries in its ID, else nil.
    nonisolated static func bundleID(fromActivityID id: String) -> String? {
        let prefix = idPrefix + "."
        guard id.hasPrefix(prefix), id.count > prefix.count else { return nil }
        return String(id.dropFirst(prefix.count))
    }

    /// Apps playing sound now, from `audio.clients` ("<id> (out) · <id> (in, out)"): output only,
    /// never qalm itself.
    nonisolated static func playing(_ value: MetricValue?, ownBundleID: String?) -> Set<String> {
        guard let text = SensorValues.text(value), text.lowercased() != "none" else { return [] }
        var out: Set<String> = []
        for entry in text.components(separatedBy: "·") {
            let trimmed = entry.trimmingCharacters(in: .whitespaces)
            guard let open = trimmed.firstIndex(of: "(") else { continue }
            let roles = trimmed[open...].lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "()"))
                .components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard roles.contains("out"), !roles.contains("in") else { continue }
            let id = trimmed[..<open].trimmingCharacters(in: .whitespaces)
            guard !id.isEmpty, id != ownBundleID else { continue }
            out.insert(id)
        }
        return out
    }

    override func start() { evaluate() }

    override func resync() { evaluate() }

    override func handle(_ batch: [MetricID: MetricValue], previous: [MetricID: MetricValue]) {
        if batch[Self.clients] != nil { evaluate() }
    }

    override func willUninstall() {
        pendingToken = nil
        pendingSet = []
        shownBundleID = nil
    }

    private var current: Set<String> { Self.playing(value(Self.clients), ownBundleID: env.ownBundleID) }

    private func evaluate() {
        let now = current
        // A break in an app's output restarts its wait.
        pendingSet.formIntersection(now)
        if let shown = shownBundleID {
            if now.contains(shown) { return }
            end(Self.activityID(bundleID: shown))
            shownBundleID = nil
        }
        guard !now.isEmpty else {
            pendingToken = nil
            pendingSet = []
            return
        }
        if pendingToken == nil || pendingSet.isEmpty {
            arm(now)
        }
    }

    private func arm(_ apps: Set<String>) {
        pendingSet = apps
        pendingToken = env.scheduler?.schedule(after: Self.debounceSeconds) { [weak self] in self?.fire() }
    }

    private func fire() {
        pendingToken = nil
        let steady = pendingSet.intersection(current)
        pendingSet = []
        guard let app = steady.sorted().first else {
            // Whatever plays now started later: it gets its own full wait.
            if !current.isEmpty { arm(current) }
            return
        }
        show(app)
    }

    private func show(_ bundleID: String) {
        shownBundleID = bundleID
        let name = env.appName(bundleID)
        let player = Self.players.contains(bundleID)
        post(Activity(id: Self.activityID(bundleID: bundleID), kind: .nowPlaying, lifetime: .ongoing,
                      glyph: ActivityGlyph(symbol: "play.fill", tint: .primary), readout: .text("Playing"),
                      title: name, subtitle: player ? nil : "Playing audio"))
    }
}
