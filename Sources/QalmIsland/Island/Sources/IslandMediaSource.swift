import Foundation
import QalmCore

/// `media.nowPlaying.<bundle id>`: ongoing while a media app plays sound ("Spotify ·
/// Playing", "Google Chrome · Playing audio", "Web audio"). No track names: the trigger is
/// `audio.clients`, which the audio probe keeps current from CoreAudio's public
/// `kAudioProcessPropertyIsRunningOutput` listeners; on each change the processes (with PIDs)
/// are read from Core Audio through `IslandAppDirectory` (no MediaRemote, no private API, no
/// Apple events, no timer of its own). Reading another app's Now Playing info needs private API,
/// so the universal signal is the app's own declaration of what it is.
///
/// - Audio usually comes from a helper process (a Chromium/Electron `… Helper.app`, Safari's
///   `com.apple.WebKit.GPU`): `IslandAppDirectory` resolves it to its app (containing bundle,
///   parent process) for ANY app; the WebKit GPU process, shared by every WebKit app, reads
///   "Web audio".
/// - Any app counts whose bundle says its sound is the point (LSApplicationCategoryType music,
///   video, entertainment) or that opens web pages (a browser, from LaunchServices). Other apps
///   (Electron apps, games, tools) often keep a silent output running, which would read
///   "Playing" forever. The `players`/`browsers` tables only add well-known apps that declare no
///   category; an unknown app never needs them.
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
    nonisolated static func debounceSeconds(for apps: [IslandAppIdentity]) -> Double {
        apps.contains { $0.role == .player } ? playerDebounceSeconds : browserDebounceSeconds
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

    /// The apps playing now, by key (their identities, for the title and icon).
    private var identities: [String: IslandAppIdentity] = [:]

    override var metrics: (event: Set<MetricID>, passive: Set<MetricID>) { ([Self.clients], []) }

    /// The activity ID for an app.
    nonisolated static func activityID(bundleID: String) -> String { "\(idPrefix).\(bundleID)" }

    /// The app whose icon an activity of this source shows, else nil (web audio has no one app).
    nonisolated static func bundleID(fromActivityID id: String) -> String? {
        let prefix = idPrefix + "."
        guard id.hasPrefix(prefix), id.count > prefix.count else { return nil }
        let bundleID = String(id.dropFirst(prefix.count))
        // Web audio has no one app; an unbundled process (`pid.<n>`) or a bare path has no bundle ID.
        return bundleID == webAudioID || bundleID.hasPrefix("pid.") || bundleID.hasPrefix("/") ? nil : bundleID
    }

    /// The app a process belongs to: `com.google.Chrome.helper.Renderer` → `com.google.Chrome`,
    /// `com.tinyspeck.slackmacgap.helper` → `com.tinyspeck.slackmacgap` (Chromium and Electron
    /// name their helpers after the app). Any other ID is the app itself.
    nonisolated static func owningApp(_ bundleID: String) -> String {
        let parts = bundleID.split(separator: ".")
        guard let index = parts.firstIndex(where: { $0.lowercased() == "helper" }), index > 0 else { return bundleID }
        return parts[..<index].joined(separator: ".")
    }

    /// Media apps playing sound now, by identity key: output only, never qalm itself, never an
    /// app that also records (a call: the microphone already shows), never an app whose sound is
    /// not the point (see the type's notes).
    static func playing(_ processes: [IslandAudioProcess], ownBundleID: String?, ownPID: Int32? = nil,
                        apps: IslandAppDirectory) -> [String: IslandAppIdentity] {
        // Only qalm's own process: one it started still counts.
        func isOwn(_ process: IslandAudioProcess) -> Bool {
            if let ownPID, process.pid == ownPID { return true }
            guard let ownBundleID, let id = process.bundleID else { return false }
            return id == ownBundleID || owningApp(id) == ownBundleID
        }
        var recording: Set<String> = []
        var out: [String: IslandAppIdentity] = [:]
        for process in processes where !isOwn(process) {
            guard let identity = apps.identity(pid: process.pid, bundleID: process.bundleID), !identity.isSystem else { continue }
            if process.input {
                recording.insert(identity.key)
            } else if process.output, identity.role != .other {
                out[identity.key] = identity
            }
        }
        return out.filter { !recording.contains($0.key) }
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
        identities = [:]
    }

    /// Keys of the apps playing now (`identities` is refreshed with them).
    private var current: Set<String> {
        #if QALM_ISLAND_DEMO
        if let demoPlaying {
            for id in demoPlaying where identities[id] == nil {
                identities[id] = apps.identity(pid: nil, bundleID: id)
            }
            return demoPlaying
        }
        #endif
        let now = Self.playing(apps.audioProcesses(clients: value(Self.clients), date: env.hub.latest(Self.clients)?.date),
                               ownBundleID: env.ownBundleID, ownPID: env.ownPID, apps: apps)
        identities.merge(now) { _, new in new }
        if let shown = shownBundleID {
            identities = identities.filter { now[$0.key] != nil || $0.key == shown }
        } else {
            identities = now
        }
        return Set(now.keys)
    }

    private func role(_ key: String) -> IslandAppIdentity.MediaRole { identities[key]?.role ?? .other }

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
        let wait = Self.debounceSeconds(for: apps.compactMap { identities[$0] })
        pendingToken = env.scheduler?.schedule(after: wait) { [weak self] in self?.fire() }
    }

    private func fire() {
        pendingToken = nil
        let steady = pendingSet.intersection(current)
        pendingSet = []
        // A dedicated player before a browser that happened to start with it.
        guard let app = steady.sorted(by: { (role($0) == .player ? 0 : 1, $0) < (role($1) == .player ? 0 : 1, $1) })
            .first else {
            // Whatever plays now started later: it gets its own full wait.
            if !current.isEmpty { arm(current) }
            return
        }
        show(app)
    }

    private func show(_ key: String) {
        shownBundleID = key
        let identity = identities[key]
        let web = key == Self.webAudioID
        let id = Self.activityID(bundleID: key)
        post(Activity(id: id, kind: .nowPlaying, lifetime: .ongoing,
                      glyph: ActivityGlyph(symbol: web ? "globe" : "play.fill", tint: .primary),
                      readout: .text("Playing"), title: web ? "Web audio" : (identity?.name ?? "App"),
                      subtitle: identity?.role == .player || web ? nil : "Playing audio"))
        IslandAppPresence.set(web ? nil : identity, for: id)
    }
}
