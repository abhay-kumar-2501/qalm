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
/// - Silent for `pauseSeconds` (paused, or the app quit mid-song), the activity is re-posted as
///   "Paused" (the bars ease to a flat line) until the grace runs out and it ends; sound coming
///   back re-posts "Playing".
/// - Two players: the most recent to start wins. A player that starts while another shows takes
///   over once it has played its own debounce unbroken (a short page sound never steals it) and
///   the shown one has held for `minimumHoldSeconds`. Only a real start counts: an app that
///   played within the last `graceSeconds` (a brief dropout) is no newcomer, and the shown app
///   dropping out briefly while another keeps playing waits out its grace, so two players never
///   swap back and forth.
/// - One-shots: one at a time per stage: the debounce while a player has just started, or the
///   pause and then the rest of the grace while the shown one is silent.
/// - Richer details: the app shown (or web audio) is handed to `env.nowPlaying`, which adds the
///   track's title, artist, cover and buttons from the system's Now Playing for any app (Spotify
///   and Music over AppleScript as the fallback); without them every app keeps this generic face.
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
    /// Silent this long, the shown player reads "Paused" (longer than a track change's gap).
    nonisolated static let pauseSeconds: Double = 1.2
    /// The shown player holds at least this long before a newer one replaces it.
    nonisolated static let minimumHoldSeconds: Double = 3
    /// The readout of a paused player (`IslandFace.playing` reads it).
    nonisolated static let pausedText = "Paused"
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
    private var changesToken: ObservationToken?
    /// While the shown player is silent: marks it paused, then ends it when the grace runs out.
    private var graceToken: ObservationToken?
    /// The shown player was re-posted as paused.
    private var pausedShown = false
    /// The apps playing at the last evaluation (a newcomer is one not in it).
    private var lastPlaying: Set<String> = []
    /// When apps stopped playing, kept for `graceSeconds` (a brief dropout is no new start).
    private var stoppedAt: [String: Date] = [:]
    /// When the shown app started showing (not reset by its Paused / Playing re-posts).
    private var shownAt: Date?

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

    /// The key the music face's details are looked up by: the app's bundle ID, or web audio's
    /// (which has no one app, but the system's Now Playing may name the browser playing it).
    nonisolated static func mediaKey(fromActivityID id: String) -> String? {
        if let bundleID = bundleID(fromActivityID: id) { return bundleID }
        return id == activityID(bundleID: webAudioID) ? webAudioID : nil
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

    override func start() {
        // An off-main audio or app read landed: who plays may be known now.
        changesToken = apps.observeChanges { [weak self] in self?.evaluate() }
        // The system's Now Playing runs while this source is installed; web audio takes its details
        // only from a browser (this directory's role, from LaunchServices).
        if let nowPlaying = env.nowPlaying {
            nowPlaying.isWebHost = { [weak self] id in self?.apps.identity(pid: nil, bundleID: id)?.role == .browser }
            nowPlaying.setActive(true)
        }
        evaluate()
    }

    override func resync() { evaluate() }

    override func handle(_ batch: [MetricID: MetricValue], previous: [MetricID: MetricValue]) {
        if batch[Self.clients] != nil { evaluate() }
    }

    override func willUninstall() {
        env.nowPlaying?.follow(nil)
        changesToken = nil
        env.nowPlaying?.setActive(false)
        pendingToken = nil
        graceToken = nil
        pendingSet = []
        shownBundleID = nil
        pausedShown = false
        lastPlaying = []
        stoppedAt = [:]
        shownAt = nil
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

    /// Apps that really started playing now: not shown, not playing a moment ago, and not
    /// playing within the last `graceSeconds`.
    private func newcomers(_ now: Set<String>, at time: Date) -> Set<String> {
        now.filter { key in
            key != shownBundleID && !lastPlaying.contains(key)
                && (stoppedAt[key].map { time.timeIntervalSince($0) > Self.graceSeconds } ?? true)
        }
    }

    private func evaluate() {
        let now = current
        let time = env.now()
        let started = newcomers(now, at: time)
        defer {
            for key in lastPlaying.subtracting(now) { stoppedAt[key] = time }
            stoppedAt = stoppedAt.filter { time.timeIntervalSince($0.value) <= Self.graceSeconds }
            lastPlaying = now
        }
        if let shown = shownBundleID {
            if now.contains(shown) {
                graceToken = nil
                if pausedShown { show(shown) }                    // resumed: "Playing" again
                // A player that just started while this one plays: the most recent wins, after its
                // own unbroken debounce. A break restarts its wait.
                pendingSet.formIntersection(now)
                let newcomers = started
                if !newcomers.isEmpty {
                    arm(pendingSet.union(newcomers))
                } else if pendingSet.isEmpty {
                    pendingToken = nil
                }
            } else if let other = started.sorted().first {
                // A player that just started took over while this one stopped: no fresh wait. One
                // that was already playing alongside waits out this one's grace (a brief dropout).
                pendingToken = nil
                pendingSet = []
                graceToken = nil
                end(Self.activityID(bundleID: shown))
                show(other)
            } else {
                pendingToken = nil
                pendingSet = []
                if graceToken == nil, !pausedShown {
                    graceToken = env.scheduler?.schedule(after: Self.pauseSeconds) { [weak self] in self?.paused() }
                } else if graceToken == nil {
                    graceToken = env.scheduler?.schedule(after: Self.graceSeconds - Self.pauseSeconds) { [weak self] in
                        self?.graceEnded()
                    }
                }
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

    /// Silent for `pauseSeconds`: "Paused" (the bars rest flat) for the rest of the grace.
    private func paused() {
        graceToken = nil
        guard let shown = shownBundleID else { return }
        show(shown, paused: true)
        graceToken = env.scheduler?.schedule(after: Self.graceSeconds - Self.pauseSeconds) { [weak self] in
            self?.graceEnded()
        }
    }

    private func graceEnded() {
        graceToken = nil
        guard let shown = shownBundleID else { return }
        end(Self.activityID(bundleID: shown))
        shownBundleID = nil
        shownAt = nil
        pausedShown = false
        env.nowPlaying?.follow(nil)
        evaluate()
    }

    private func arm(_ apps: Set<String>) {
        pendingSet = apps
        let wait = Self.debounceSeconds(for: apps.compactMap { identities[$0] })
        pendingToken = env.scheduler?.schedule(after: wait) { [weak self] in self?.fire() }
    }

    private func fire() {
        pendingToken = nil
        let playing = current
        let shown = shownBundleID
        let steady = pendingSet.intersection(playing).subtracting(shown.map { [$0] } ?? [])
        pendingSet = []
        // A dedicated player before a browser that happened to start with it.
        guard let app = steady.sorted(by: { (role($0) == .player ? 0 : 1, $0) < (role($1) == .player ? 0 : 1, $1) })
            .first else {
            // Whatever plays now started later: it gets its own full wait.
            if shown == nil, !playing.isEmpty { arm(playing) }
            return
        }
        if let shown, playing.contains(shown), let shownAt {
            let held = env.now().timeIntervalSince(shownAt)
            if held < Self.minimumHoldSeconds {
                // The shown player has not held long enough: the newcomer waits for it.
                pendingSet = steady
                pendingToken = env.scheduler?.schedule(after: Self.minimumHoldSeconds - held) { [weak self] in self?.fire() }
                return
            }
        }
        if let shown {
            // The most recent player wins over the one showing.
            graceToken = nil
            end(Self.activityID(bundleID: shown))
        }
        show(app)
    }

    private func show(_ key: String, paused: Bool = false) {
        if shownBundleID != key { shownAt = env.now() }
        shownBundleID = key
        pausedShown = paused
        let identity = identities[key]
        let web = key == Self.webAudioID
        let id = Self.activityID(bundleID: key)
        post(Activity(id: id, kind: .nowPlaying, lifetime: .ongoing,
                      glyph: ActivityGlyph(symbol: web ? "globe" : (paused ? "pause.fill" : "play.fill"), tint: .primary),
                      readout: .text(paused ? Self.pausedText : "Playing"), title: web ? "Web audio" : (identity?.name ?? "App"),
                      subtitle: identity?.role == .player || web ? nil : "Playing audio"))
        IslandAppPresence.set(web ? nil : identity, for: id)
        // Web audio too: the system's Now Playing may name the browser playing it.
        env.nowPlaying?.follow(web ? key : identity?.bundleID ?? key)
    }
}
