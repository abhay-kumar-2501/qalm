import Foundation
import QalmCore

/// `media.nowPlaying.<bundle id>`: ongoing while a media player plays sound ("Spotify ·
/// Playing", "Google Chrome · Playing audio", "Web audio"). No track names: the only input is
/// `audio.clients`, which the audio probe keeps current from CoreAudio's public
/// `kAudioProcessPropertyIsRunningOutput` listeners (no MediaRemote, no private API, no Apple
/// events, no timer of its own).
///
/// - Audio usually comes from a helper process (`com.google.Chrome.helper`, an Electron app's
///   `.helper`, Safari's `com.apple.WebKit.GPU`): a helper is resolved to its app, and the WebKit
///   GPU process, shared by every WebKit app, reads "Web audio".
/// - Only known players and browsers count: other apps (Electron apps, games, tools) often keep a
///   silent output running, which would read "Playing" forever.
/// - A player counts once its output has run for `debounceSeconds(for:)` unbroken: 0.3 s for a
///   dedicated player (its sound is the music), 1.5 s for a browser (short page sounds never show;
///   show), and stays through gaps up to `graceSeconds` (a track change, a pause to seek); another
///   player taking over meanwhile shows at once. qalm itself and apps that also record (a call:
///   the microphone already shows) are left out.
/// - One-shots: the debounce while a player has just started, or the grace while it just stopped.
@MainActor final class IslandMediaSource: IslandActivitySource {
    nonisolated static let clients: MetricID = "audio.clients"
    nonisolated static let idPrefix = "media.nowPlaying"
    /// Output must run this long, unbroken, before the Island shows it.
    nonisolated static let playerDebounceSeconds: Double = 0.3
    nonisolated static let browserDebounceSeconds: Double = 1.5

    /// The wait before apps that just started playing show: a player's start is music at once, a
    /// browser's may be a short page sound.
    nonisolated static func debounceSeconds(for apps: Set<String>) -> Double {
        apps.contains(where: players.contains) ? playerDebounceSeconds : browserDebounceSeconds
    }
    /// The activity stays this long after the output stops (short gaps never flicker it).
    nonisolated static let graceSeconds: Double = 3
    /// WebKit's GPU process plays the sound of Safari and every other WebKit view.
    nonisolated static let webAudioID = "com.apple.WebKit.GPU"

    /// Players whose sound is the point: "Playing".
    nonisolated static let players: Set<String> = [
        "com.apple.Music", "com.apple.podcasts", "com.apple.TV", "com.apple.QuickTimePlayerX",
        "com.spotify.client", "org.videolan.vlc", "com.colliderli.iina", "com.tidal.desktop",
        "com.amazon.music", "com.deezer.deezer-desktop", "com.apple.iBooksX", "com.apple.Audible",
    ]
    /// Browsers, resolved from their helpers: "Playing audio".
    nonisolated static let browsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "com.google.Chrome.beta", "com.microsoft.edgemac",
        "com.brave.Browser", "company.thebrowser.Browser", "org.mozilla.firefox", "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi", webAudioID,
    ]

    /// The app shown, if any.
    private(set) var shownBundleID: String?
    /// Players playing since the pending debounce was armed (each must still play when it fires).
    private var pendingSet: Set<String> = []
    private var pendingToken: ObservationToken?
    /// While the shown player is silent: ends it when it runs out.
    private var graceToken: ObservationToken?

    /// Pending one-shots (the debounce or the grace), for the budget tests and Diagnostics.
    var pendingOneShots: Int { (pendingToken == nil ? 0 : 1) + (graceToken == nil ? 0 : 1) }

    override var metrics: (event: Set<MetricID>, passive: Set<MetricID>) { ([Self.clients], []) }

    /// The activity ID for an app.
    nonisolated static func activityID(bundleID: String) -> String { "\(idPrefix).\(bundleID)" }

    /// The app whose icon an activity of this source shows, else nil (web audio has no one app).
    nonisolated static func bundleID(fromActivityID id: String) -> String? {
        let prefix = idPrefix + "."
        guard id.hasPrefix(prefix), id.count > prefix.count else { return nil }
        let bundleID = String(id.dropFirst(prefix.count))
        return bundleID == webAudioID ? nil : bundleID
    }

    /// The app a process belongs to: `com.google.Chrome.helper.Renderer` → `com.google.Chrome`,
    /// `com.tinyspeck.slackmacgap.helper` → `com.tinyspeck.slackmacgap` (Chromium and Electron
    /// name their helpers after the app). Any other ID is the app itself.
    nonisolated static func owningApp(_ bundleID: String) -> String {
        let parts = bundleID.split(separator: ".")
        guard let index = parts.firstIndex(where: { $0.lowercased() == "helper" }), index > 0 else { return bundleID }
        return parts[..<index].joined(separator: ".")
    }

    /// Players and browsers playing sound now, from `audio.clients` ("<id> (out) · <id> (in, out)"),
    /// resolved to their apps: output only, never qalm itself, never an app not on the lists.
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
            let raw = trimmed[..<open].trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty, raw != ownBundleID else { continue }
            let app = owningApp(raw)
            guard app != ownBundleID, players.contains(app) || browsers.contains(app) else { continue }
            out.insert(app)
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
        graceToken = nil
        pendingSet = []
        shownBundleID = nil
    }

    private var current: Set<String> {
        #if QALM_ISLAND_DEMO
        if let demoPlaying { return demoPlaying }
        #endif
        return Self.playing(value(Self.clients), ownBundleID: env.ownBundleID)
    }

    #if QALM_ISLAND_DEMO
    private var demoPlaying: Set<String>?
    func demo(playing: Set<String>) {
        demoPlaying = playing
        evaluate()
    }
    #endif

    private func evaluate() {
        let now = current
        if let shown = shownBundleID {
            pendingToken = nil
            pendingSet = []
            if now.contains(shown) {
                graceToken = nil
            } else if let other = now.sorted().first {
                // Another player took over while this one showed: no fresh wait.
                graceToken = nil
                end(Self.activityID(bundleID: shown))
                show(other)
            } else if graceToken == nil {
                graceToken = env.scheduler?.schedule(after: Self.graceSeconds) { [weak self] in self?.graceEnded() }
            }
            return
        }
        // A break in a player's output restarts its wait.
        pendingSet.formIntersection(now)
        guard !now.isEmpty else {
            pendingToken = nil
            pendingSet = []
            return
        }
        if pendingToken == nil || pendingSet.isEmpty { arm(now) }
    }

    private func graceEnded() {
        graceToken = nil
        guard let shown = shownBundleID else { return }
        end(Self.activityID(bundleID: shown))
        shownBundleID = nil
        evaluate()
    }

    private func arm(_ apps: Set<String>) {
        pendingSet = apps
        pendingToken = env.scheduler?.schedule(after: Self.debounceSeconds(for: apps)) { [weak self] in self?.fire() }
    }

    private func fire() {
        pendingToken = nil
        let steady = pendingSet.intersection(current)
        pendingSet = []
        // A dedicated player before a browser that happened to start with it.
        guard let app = steady.sorted(by: { (Self.players.contains($0) ? 0 : 1, $0) < (Self.players.contains($1) ? 0 : 1, $1) })
            .first else {
            // Whatever plays now started later: it gets its own full wait.
            if !current.isEmpty { arm(current) }
            return
        }
        show(app)
    }

    private func show(_ bundleID: String) {
        shownBundleID = bundleID
        let web = bundleID == Self.webAudioID
        post(Activity(id: Self.activityID(bundleID: bundleID), kind: .nowPlaying, lifetime: .ongoing,
                      glyph: ActivityGlyph(symbol: web ? "globe" : "play.fill", tint: .primary),
                      readout: .text("Playing"), title: web ? "Web audio" : env.appName(bundleID),
                      subtitle: Self.players.contains(bundleID) || web ? nil : "Playing audio"))
    }
}
