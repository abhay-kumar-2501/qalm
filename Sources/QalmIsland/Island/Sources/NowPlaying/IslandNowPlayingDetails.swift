import Foundation
import Observation
import QalmCore
import SwiftUI

/// The current track of the player the Island shows: title, artist, play state, cover and the
/// transport buttons. The music face reads it; without it (nothing known) the face is the generic
/// one: the app's icon and its tint.
///
/// Two routes, the first preferred:
/// 1. **The system's Now Playing, for any app** (`IslandNowPlayingFeed`: the bundled
///    mediaremote-adapter's `stream`). Used for the shown app whenever the system reports it (a
///    browser tab, Spotify, Music, Podcasts, VLC...). Its buttons follow the player's own
///    supported commands and are sent through the adapter's `send` (`IslandCommandCoalescer`).
/// 2. **The AppleScript adapters** (Spotify, Music), the fallback: used only while the system
///    route is unavailable (the helper is missing, unsigned, refused, or kept stopping) or after
///    a send failed. Their buttons are AppleScript commands.
/// Without either, the face keeps what it knows (the app's icon and bars) and offers no buttons.
///
/// - `IslandMediaSource` calls `follow(_:)` with the app it shows (nil when nothing shows). Only a
///   player with an adapter is followed; any other app clears the details at once.
/// - While following, the player's distributed notification triggers a read (no timer, no
///   polling). Reads never overlap: one arriving mid-read runs once when it finishes.
/// - Automation: the first time a player is followed, the system is asked once
///   (`AEDeterminePermissionToAutomateTarget`, prompting only if the user has never decided).
///   Later follows only read the status, never prompt. Not granted: the generic face, no
///   scripts, and no retry until the player is followed again.
/// - Every script, permission check, fetch and decode runs off the main thread; results from a
///   player no longer followed are dropped.
/// - Only an explicit stop (the player's state, its notification, or it no longer running) and
///   a refusal (-1743) clear the details; any other failed read keeps the last ones.
/// - Nothing is followed while the Island cannot be seen (`setSurfaceVisible`).
@MainActor @Observable final class IslandNowPlayingDetails {
    struct Detail: Equatable {
        var bundleID: String
        var title: String?
        var artist: String?
        var state: IslandTrackInfo.State
        var art: IslandAlbumArt?

        static func == (a: Detail, b: Detail) -> Bool {
            a.bundleID == b.bundleID && a.title == b.title && a.artist == b.artist && a.state == b.state
                && a.art?.key == b.art?.key
        }
    }

    /// What the face shows now (nil: the generic face).
    private(set) var detail: Detail?

    @ObservationIgnored private let adapters: [String: any IslandPlayerAdapter]
    @ObservationIgnored private let runner: any IslandScriptRunning
    @ObservationIgnored private let permission: any IslandAutomationPermission
    @ObservationIgnored private let notifications: any IslandPlayerNotifying
    @ObservationIgnored let loader: IslandArtworkLoader

    /// The system's Now Playing (nil: the AppleScript adapters only, as in tests that pass none).
    @ObservationIgnored let feed: IslandNowPlayingFeed?
    /// The latest system state (nil: nothing playing, or the feed is not working).
    private(set) var system: IslandSystemNowPlaying?
    /// The system state's cover, decoded (it may still be the previous one while a new one decodes).
    private(set) var systemArt: IslandAlbumArt?
    @ObservationIgnored private var systemArtKey: String?
    @ObservationIgnored private var systemArtLoad: Task<Void, Never>?
    /// The adapter's `send` failed: its buttons are gone for this session; Spotify and Music fall
    /// back to AppleScript.
    private(set) var sendFailed = false
    @ObservationIgnored private let commands: IslandCommandCoalescer?
    /// Whether an app is a web browser (the media source sets it from its app directory): web
    /// audio, which has no one app, takes the system's details only from a browser.
    @ObservationIgnored var isWebHost: @MainActor (String) -> Bool = { $0.hasPrefix(IslandAppDirectory.webKitPrefix) }
    /// The media source is installed (the Island runs with music on).
    @ObservationIgnored private(set) var active = false
    /// The Mac is locked, asleep or under the screen saver.
    @ObservationIgnored private(set) var suspended = false
    /// AppleScript commands run (tests).
    @ObservationIgnored private(set) var scriptCommands = 0
    /// For the optimistic play/pause deadline (nil: it reverts only when a send fails).
    @ObservationIgnored private let scheduler: (any OneShotScheduling)?
    /// A play/pause press shown at once, before the player confirms it: the face it is for and the
    /// state it shows. Cleared when the player reports that state, when the send fails, or after
    /// `optimisticSeconds` without a confirmation (the last reported state shows again).
    private(set) var optimistic: (key: String, playing: Bool)?
    /// A seek shown at once, until the player reports a new position (or the send times out).
    private(set) var pendingSeek: (key: String, seconds: Double, at: Date)?
    @ObservationIgnored private var pendingSeekToken: ObservationToken?
    /// A seek failed: no more seeking this session.
    private(set) var seekFailed = false
    private var pressFailures = 0
    private var retry: IslandCommandCoalescer.Press?
    @ObservationIgnored private var retryToken: ObservationToken?
    private var seekFailures = 0
    @ObservationIgnored private var optimisticToken: ObservationToken?

    /// The player followed now (only one with an adapter).
    @ObservationIgnored private(set) var followed: String?
    @ObservationIgnored private var notificationToken: ObservationToken?
    /// Players the system was asked about this session (never asked again).
    @ObservationIgnored private(set) var asked: Set<String> = []
    /// The followed player's permission, read once per follow (nil: not read yet).
    @ObservationIgnored private var permitted: Bool?
    /// Bumped on every follow change: results of an older follow are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// Test hook: the work in flight (`IslandPendingWork`); nil in the app.
    @ObservationIgnored private let work: IslandPendingWork?
    @ObservationIgnored private var readAgain = false
    /// Test hook: reads finished.
    @ObservationIgnored private(set) var reads = 0
    /// The player the media source shows (followed only while the Island can be seen).
    @ObservationIgnored private var wanted: String?
    /// The Island is on screen (not hidden, locked, asleep or under the screen saver).
    @ObservationIgnored private(set) var surfaceVisible = true

    init(adapters: [any IslandPlayerAdapter], runner: any IslandScriptRunning, permission: any IslandAutomationPermission,
         notifications: any IslandPlayerNotifying, fetcher: any IslandArtworkFetching,
         feed: IslandNowPlayingFeed? = nil, sender: (any IslandMediaCommandSending)? = nil,
         scheduler: (any OneShotScheduling)? = nil, work: IslandPendingWork? = nil) {
        self.work = work
        var byID: [String: any IslandPlayerAdapter] = [:]
        for adapter in adapters { byID[adapter.bundleID] = adapter }
        self.adapters = byID
        self.runner = runner
        self.permission = permission
        self.notifications = notifications
        loader = IslandArtworkLoader(fetcher: fetcher)
        self.feed = feed
        self.scheduler = scheduler
        commands = sender.map { IslandCommandCoalescer(sender: $0, work: work) }
        feed?.onUpdate = { [weak self] state, artwork in self?.systemUpdated(state, artwork: artwork) }
        feed?.onStatus = { [weak self] _ in self?.routeChanged() }
        commands?.onResult = { [weak self] press, result in self?.sent(press, result: result) }
    }

    /// The AppleScript fallback adapters: Spotify and Music. No other app is named anywhere.
    nonisolated static let liveAdapters: [any IslandPlayerAdapter] = [SpotifyAdapter(), MusicAdapter()]

    /// How many live details this process has made (Apple events, TCC, network); the tests
    /// assert it never moves.
    static var liveCreated = 0

    /// The app's live details: the system's Now Playing through the bundled adapter, then
    /// Spotify and Music over AppleScript. Only `IslandFeature.Dependencies.live()` calls this:
    /// NO TEST MAY CALL `live()` (it starts perl, sends real Apple events, may show the Automation
    /// prompt and fetches from the network); tests build the details from fakes.
    static func live() -> IslandNowPlayingDetails {
        liveCreated += 1
        return IslandNowPlayingDetails(adapters: liveAdapters, runner: LiveIslandScriptRunner(),
                                       permission: LiveIslandAutomationPermission(),
                                       notifications: LiveIslandPlayerNotifications(), fetcher: LiveIslandArtworkFetcher(),
                                       feed: IslandNowPlayingFeed(scheduler: RunLoopScheduler(),
                                                                  makeStream: { await IslandAdapterPaths.makeLiveStream() }),
                                       sender: IslandAdapterCommandSender(), scheduler: RunLoopScheduler())
    }

    /// The details for the face of `key` (an app's bundle ID, or web audio's): the system's when
    /// it reports that app, else an AppleScript adapter's; nil for any other app.
    func detail(for key: String?) -> Detail? {
        guard let key else { return nil }
        if let system = systemState(for: key) {
            let app = key == IslandMediaSource.webAudioID ? (system.parentBundleID ?? system.bundleID ?? key) : key
            return Detail(bundleID: app, title: system.title, artist: system.artist,
                          state: shownState(key, reported: system.playing == false ? .paused : .playing),
                          art: system.artworkKey == nil ? nil : systemArt)
        }
        guard var detail, detail.bundleID == key else { return nil }
        detail.state = shownState(key, reported: detail.state)
        return detail
    }

    /// The reported state, or the press that is waiting for the player to confirm it.
    private func shownState(_ key: String, reported: IslandTrackInfo.State) -> IslandTrackInfo.State {
        guard let optimistic, optimistic.key == key, reported != .stopped else { return reported }
        return optimistic.playing ? .playing : .paused
    }

    /// What the player itself last reported for `key` (no optimistic press).
    private func reportedPlaying(_ key: String) -> Bool? {
        if let system = systemState(for: key) { return system.playing }
        guard let detail, detail.bundleID == key else { return nil }
        return detail.state == .playing
    }

    /// The system's state when the feed works and it is about the app of `key`.
    func systemState(for key: String) -> IslandSystemNowPlaying? {
        guard feed?.status == .working, let system, system.isMedia else { return nil }
        return Self.matches(system, key: key, isWebHost: isWebHost) ? system : nil
    }

    /// Whether the system's Now Playing is the app of `key`: the app itself, the app it plays for,
    /// or the app its helper is named after. Web audio (WebKit's shared process, no one app):
    /// a browser or WebKit process that is playing now. Pure but for `isWebHost`.
    static func matches(_ system: IslandSystemNowPlaying, key: String, isWebHost: (String) -> Bool) -> Bool {
        let apps = system.apps
        guard key == IslandMediaSource.webAudioID else { return apps.contains(key) }
        guard system.playing == true else { return false }
        return apps.contains { $0 == key || $0.hasPrefix(IslandAppDirectory.webKitPrefix) || isWebHost($0) }
    }

    /// The Island shows `bundleID` now (nil: nothing). Idempotent. Followed only while the Island
    /// is on screen (`setSurfaceVisible`).
    func follow(_ bundleID: String?) {
        wanted = bundleID
        apply(follow: surfaceVisible ? bundleID : nil)
    }

    /// The Island's surface was hidden (locked, asleep, screen saver, hidden) or shown again:
    /// nothing is read while it cannot be seen; shown again, the player is followed afresh.
    func setSurfaceVisible(_ visible: Bool) {
        guard visible != surfaceVisible else { return }
        surfaceVisible = visible
        apply(follow: visible ? wanted : nil)
    }

    /// The media source is installed (true) or removed (false): the system's stream runs only
    /// while it is installed and the Mac is awake and unlocked.
    func setActive(_ active: Bool) {
        guard active != self.active else { return }
        self.active = active
        feed?.setWanted(active && !suspended)
    }

    /// Locked, asleep or under the screen saver (true): the stream is ended until it is not.
    func setSuspended(_ suspended: Bool) {
        guard suspended != self.suspended else { return }
        self.suspended = suspended
        feed?.setWanted(active && !suspended)
    }

    /// The AppleScript adapters are used: no system route, it is unavailable, or a send failed.
    var usesScripts: Bool { feed == nil || feed?.status.isUnavailable == true || sendFailed }

    /// The feed's status changed, or a send failed: the AppleScript adapters take over (or step
    /// back) for the shown player.
    private func routeChanged() {
        if feed?.status != .working, system != nil { systemUpdated(nil, artwork: nil) }
        apply(follow: surfaceVisible ? wanted : nil)
    }

    private func systemUpdated(_ state: IslandSystemNowPlaying?, artwork: Data?) {
        // A new position from the player ends a seek waiting for it.
        if pendingSeek != nil, state?.elapsed != system?.elapsed || state?.timestamp != system?.timestamp || state == nil {
            clearPendingSeek()
        }
        if state != system { system = state }
        confirmOptimistic()
        guard let key = state?.artworkKey else {
            systemArtLoad?.cancel()
            systemArtLoad = nil
            systemArtKey = nil
            if systemArt != nil { systemArt = nil }
            return
        }
        guard key != systemArtKey || (artwork != nil && systemArt?.key != key && systemArtLoad == nil) else { return }
        systemArtKey = key
        systemArtLoad?.cancel()
        systemArtLoad = nil
        guard let artwork else {
            if systemArt?.key != key { systemArt = nil }
            return
        }
        let loader = loader
        // Decoded off main (`IslandArtworkLoader`: ImageIO thumbnail, 4096 px cap); the bytes are
        // dropped once decoded.
        systemArtLoad = work.task { [weak self] in
            let art = await Self.loadArt(loader, key: key, artwork: .data(artwork), hosts: [])
            guard let self, !Task.isCancelled, self.systemArtKey == key else { return }
            self.systemArtLoad = nil
            self.systemArt = art
            self.artLoads += 1
        }
    }

    private func apply(follow bundleID: String?) {
        let target = usesScripts ? bundleID.flatMap { adapters[$0] == nil ? nil : $0 } : nil
        guard target != followed else { return }
        reset()
        notificationToken = nil
        permitted = nil
        followed = target
        guard let target, let adapter = adapters[target] else { return }
        notificationToken = notifications.observe(adapter.changeNotification) { [weak self] state in
            self?.playerChanged(reportedState: state)
        }
        refresh()
    }

    /// Drops every read, cover load and detail of the current follow.
    private func reset() {
        generation += 1
        reading?.cancel()
        reading = nil
        readAgain = false
        artLoad?.cancel()
        artLoad = nil
        staleCover?.cancel()
        staleCover = nil
        artKey = nil
        if detail != nil { detail = nil }
    }

    /// The followed player's notification. "Stopped" (also posted while it quits) clears the
    /// details without a script: an Apple event to a player that is quitting would relaunch it.
    func playerChanged(reportedState: String?) {
        if reportedState?.lowercased() == "stopped" {
            reset()
            return
        }
        refresh()
    }

    /// The followed player says something changed: read it again.
    func refresh() {
        guard let bundleID = followed, let adapter = adapters[bundleID] else { return }
        if reading != nil {
            readAgain = true
            return
        }
        let generation = generation
        let checkPermission = permitted == nil
        let ask = !asked.contains(bundleID)
        // The cover the player already handed over (or that is loading or failed): not sent again,
        // except a failed one whose retry is due (Music then hands its bytes over once more).
        let knownKey = artKey.flatMap { retryDue($0) ? nil : $0 }
        let runner = runner, permission = permission
        reading = work.task { [weak self] in
            if checkPermission {
                let status = await Self.determine(permission, bundleID: bundleID, ask: ask)
                guard let self, self.generation == generation else { return }
                // Only a real answer uses up the one ask (not "not running yet").
                if status != .undetermined { self.asked.insert(bundleID) }
                self.permitted = status == .granted
            }
            guard let self, self.generation == generation else { return }
            guard self.permitted == true else {
                self.finishRead(generation)
                return
            }
            let outcome = await Self.read(adapter, runner: runner, knownArtworkKey: knownKey)
            guard self.generation == generation else { return }
            switch outcome {
            case .track(let info): self.apply(info, bundleID: bundleID)
            case .stopped: self.apply(IslandTrackInfo(state: .stopped), bundleID: bundleID)
            case .denied:
                // Refused after all (revoked in System Settings): the generic face, no more events.
                self.permitted = false
                self.apply(IslandTrackInfo(state: .stopped), bundleID: bundleID)
            case .unreadable: break   // a timeout or a glitch: the last details stay
            }
            self.finishRead(generation)
        }
    }

    /// The cover key of the current track (requested: loaded, loading or failed).
    @ObservationIgnored private var artKey: String?
    @ObservationIgnored private var artLoad: Task<Void, Never>?
    /// Covers that could not be had, and when: not tried again for `failedRetrySeconds`, then
    /// tried once more on the next read (even for the track still playing). Capped.
    @ObservationIgnored private var failedArtKeys = IslandLRU<Date>(capacity: IslandArtworkLoader.cacheCapacity)
    nonisolated static let failedRetrySeconds: Double = 60
    /// The clock for the retry (tests move it forward instead of waiting a minute).
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }
    /// While a new track's cover loads, the old one shows at most this long, then the app's icon.
    nonisolated static let staleCoverSeconds: Double = 0.5
    @ObservationIgnored private var staleCover: Task<Void, Never>?

    private func failedRecently(_ key: String) -> Bool {
        guard let at = failedArtKeys.get(key) else { return false }
        return now().timeIntervalSince(at) < Self.failedRetrySeconds
    }

    /// The cover under `key` failed, and long enough ago to try again.
    private func retryDue(_ key: String) -> Bool {
        guard let at = failedArtKeys.get(key) else { return false }
        return now().timeIntervalSince(at) >= Self.failedRetrySeconds
    }

    private func apply(_ info: IslandTrackInfo?, bundleID: String) {
        guard let info, info.state != .stopped else {
            artLoad?.cancel()
            artLoad = nil
            staleCover?.cancel()
            staleCover = nil
            artKey = nil
            if detail != nil { detail = nil }
            return
        }
        let key = info.artworkKey
        // The old cover stays while the new one loads (at most `staleCoverSeconds`, then the
        // icon), and cross-fades to it; a track with no cover at all shows the icon at once.
        let art = key == nil ? nil : detail?.art
        let next = Detail(bundleID: bundleID, title: info.title, artist: info.artist, state: info.state, art: art)
        if next != detail { detail = next }
        if let retry, retry.key == bundleID { retryOverScripts(retry) }
        confirmOptimistic()
        guard key != artKey || key.map(retryDue) == true else { return }
        artKey = key
        artLoad?.cancel()
        artLoad = nil
        staleCover?.cancel()
        staleCover = nil
        guard let key, let artwork = info.artwork, artwork != .unchanged, !failedRecently(key) else {
            if key != nil, var detail { detail.art = nil; self.detail = detail }   // a failed cover: the icon
            return
        }
        let generation = generation, loader = loader, hosts = adapters[bundleID]?.artworkHosts ?? []
        if detail?.art != nil {
            // The previous track's cover may show only briefly: then the icon, until the new one lands.
            staleCover = work.task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.staleCoverSeconds))
                guard let self, !Task.isCancelled, self.generation == generation, self.artKey == key,
                      var detail = self.detail, let art = detail.art, art.key != key else { return }
                detail.art = nil
                self.detail = detail
            }
        }
        failedArtKeys.remove(key)          // trying now: no second retry while this one runs
        // Its own task: a slow fetch never delays the next read (a pause shows at once).
        artLoad = work.task { [weak self] in
            let art = await Self.loadArt(loader, key: key, artwork: artwork, hosts: hosts)
            guard let self, self.generation == generation, self.artKey == key else { return }
            self.artLoad = nil
            self.staleCover?.cancel()
            self.staleCover = nil
            if art == nil { self.failedArtKeys.set(key, self.now()) }
            if var detail = self.detail, detail.bundleID == bundleID, detail.art?.key != art?.key {
                detail.art = art
                self.detail = detail
            }
            self.artLoads += 1
        }
    }

    /// Test hook: cover loads finished.
    @ObservationIgnored private(set) var artLoads = 0

    private func finishRead(_ generation: Int) {
        guard self.generation == generation else { return }
        reads += 1
        reading = nil
        if readAgain {
            readAgain = false
            refresh()
        }
    }

    // MARK: Off the main thread

    @concurrent nonisolated private static func determine(_ permission: any IslandAutomationPermission, bundleID: String,
                                                           ask: Bool) async -> IslandAutomationStatus {
        await permission.determine(bundleID: bundleID, ask: ask)
    }

    /// What a read came to. Only an explicit stop (or a quit) and a refusal clear the details.
    enum ReadOutcome: Sendable {
        case track(IslandTrackInfo)
        case stopped
        case denied
        case unreadable
    }

    @concurrent nonisolated private static func read(_ adapter: any IslandPlayerAdapter, runner: any IslandScriptRunning,
                                                      knownArtworkKey: String?) async -> ReadOutcome {
        switch await runner.run(adapter.script(knownArtworkKey: knownArtworkKey), bundleID: adapter.bundleID) {
        case .fields(let fields) where fields.isEmpty: return .stopped   // the script found it not running
        case .fields(let fields):
            guard let info = adapter.parse(fields, knownArtworkKey: knownArtworkKey) else { return .unreadable }
            return info.state == .stopped ? .stopped : .track(info)
        case .notRunning: return .stopped
        case .denied: return .denied
        case .failed: return .unreadable
        }
    }

    @concurrent nonisolated private static func loadArt(_ loader: IslandArtworkLoader, key: String,
                                                         artwork: IslandTrackInfo.Artwork, hosts: Set<String>) async -> IslandAlbumArt? {
        await loader.art(key: key, artwork: artwork, hosts: hosts)
    }

    // MARK: Transport

    /// How long a play/pause press shows before the player must confirm it: the send's own limit.
    nonisolated static let optimisticSeconds = IslandAdapterCommandSender.timeout

    /// The buttons the face of `key` offers now, in reading order; empty when nothing can be sent.
    /// - System route: only what the player has enabled (its supported commands).
    /// - AppleScript route (Spotify, Music, with permission, a track known): all three.
    func controls(for key: String?) -> [IslandMediaControl] {
        guard let key else { return [] }
        if commands != nil, !sendFailed, let system = systemState(for: key) {
            let playing = shownState(key, reported: system.playing == false ? .paused : .playing) == .playing
            return IslandMediaControl.ordered.filter {
                IslandSystemNowPlaying.command(for: $0, commands: system.commands, playing: playing) != nil
            }
        }
        return scriptAdapter(for: key) == nil ? [] : IslandMediaControl.ordered
    }

    /// Whether the face of `key` shows as playing (the press waiting for confirmation included).
    func isPlaying(_ key: String) -> Bool? {
        guard let reported = reportedPlaying(key) else { return nil }
        return shownState(key, reported: reported ? .playing : .paused) == .playing
    }

    /// The AppleScript adapter that may send commands for `key` now.
    private func scriptAdapter(for key: String) -> (any IslandPlayerAdapter)? {
        guard followed == key, permitted == true, let adapter = adapters[key], detail?.bundleID == key,
              adapter.commandScript(.playPause, play: true) != nil else { return nil }
        return adapter
    }

    /// Runs a button of the face of `key`. Play/pause flips the face at once (optimistic).
    func perform(_ control: IslandMediaControl, for key: String) {
        let playing = isPlaying(key) ?? false
        if commands != nil, !sendFailed, let system = systemState(for: key),
           let command = IslandSystemNowPlaying.command(for: control, commands: system.commands, playing: playing) {
            if control == .playPause { flip(key, to: !playing) }
            commands?.press(.command(command), for: key, control: control)
            return
        }
        guard let adapter = scriptAdapter(for: key), let script = adapter.commandScript(control, play: !playing) else { return }
        if control == .playPause { flip(key, to: !playing) }
        runScript(script, adapter: adapter, key: key, control: control)
    }

    private func runScript(_ script: String, adapter: any IslandPlayerAdapter, key: String, control: IslandMediaControl) {
        scriptCommands += 1
        let runner = runner, generation = generation
        work.task { [weak self] in
            let outcome = await Self.runCommand(runner, script: script, bundleID: adapter.bundleID)
            guard let self else { return }
            if case .fields(let fields) = outcome, !fields.isEmpty {} else if control == .playPause {
                self.revertOptimistic(key)
            }
            guard self.generation == generation else { return }
            self.refresh()
        }
    }

    @concurrent nonisolated private static func runCommand(_ runner: any IslandScriptRunning, script: String,
                                                            bundleID: String) async -> IslandScriptOutcome {
        await runner.run(script, bundleID: bundleID)
    }

    /// Failures in a row (presses, seeks) before the adapter's route is given up for the session.
    nonisolated static let failureLimit = 3

    /// A send finished. One refusal or timeout only undoes what that press showed; the adapter's
    /// buttons end for the session after `failureLimit` failures in a row, or at once when the
    /// helper cannot be used. Then Spotify and Music fall back to AppleScript (the press is
    /// retried there), any other player shows no buttons. A success starts the count again.
    private func sent(_ press: IslandCommandCoalescer.Press, result: IslandSendResult) {
        guard press.control != nil else {
            seekSent(result)
            return
        }
        guard result != .success else {
            pressFailures = 0
            return
        }
        let control = press.control!
        if control == .playPause { revertOptimistic(press.key) }
        pressFailures += 1
        guard result == .unusable || pressFailures >= Self.failureLimit, !sendFailed else { return }
        latchSendRoute()
        retryOverScripts(press)
    }

    /// The press that failed goes over AppleScript, once: now if that route is ready, else when
    /// the player's details arrive (within `optimisticSeconds`, then it is dropped).
    private func retryOverScripts(_ press: IslandCommandCoalescer.Press) {
        guard let control = press.control else { return }
        let target = press.request == .command(.play)             // the state a play/pause press asked for
        guard let adapter = scriptAdapter(for: press.key), let script = adapter.commandScript(control, play: target) else {
            guard adapters[press.key] != nil, retry == nil else { return }
            retry = press
            retryToken = scheduler?.schedule(after: Self.optimisticSeconds) { [weak self] in
                self?.retry = nil
                self?.retryToken = nil
            }
            return
        }
        retry = nil
        retryToken = nil
        if control == .playPause { flip(press.key, to: target) }
        runScript(script, adapter: adapter, key: press.key, control: control)
    }

    /// A seek finished. A refusal sends the bar back to what the player says; the bar stops
    /// offering seeks after `failureLimit` in a row (or when the helper is unusable).
    private func seekSent(_ result: IslandSendResult) {
        guard result != .success else {
            seekFailures = 0
            return
        }
        clearPendingSeek()
        seekFailures += 1
        if result == .unusable { latchSendRoute() }
        if result == .unusable || seekFailures >= Self.failureLimit { seekFailed = true }
    }

    /// The adapter's route is over for this session: nothing queued goes to it any more, so a
    /// press is never sent through both the adapter and AppleScript.
    private func latchSendRoute() {
        guard !sendFailed else { return }
        sendFailed = true
        commands?.cancelQueued()
        routeChanged()
    }

    private func flip(_ key: String, to playing: Bool) {
        optimistic = (key, playing)
        optimisticToken = scheduler?.schedule(after: Self.optimisticSeconds) { [weak self] in
            self?.optimisticToken = nil
            self?.revertOptimistic(key)
        }
    }

    private func revertOptimistic(_ key: String) {
        guard optimistic?.key == key else { return }
        optimistic = nil
        optimisticToken = nil
    }

    /// The player reported the state the press asked for (the press is done), or it is gone (it
    /// quit mid-track: nothing to show a press on).
    private func confirmOptimistic() {
        guard let optimistic else { return }
        let reported = reportedPlaying(optimistic.key)
        guard reported == nil || reported == optimistic.playing else { return }
        self.optimistic = nil
        optimisticToken = nil
    }

    // MARK: Progress and seeking

    /// Where the track is, for the expanded card's bar: elapsed seconds now (extrapolated while
    /// playing, so the card can redraw without any update) and the duration. nil: unknown (no
    /// bar). A seek waiting for the player's confirmation shows at once.
    func progress(for key: String?, at now: Date) -> IslandMusicProgress? {
        guard let key, let system = systemState(for: key), let duration = system.duration else { return nil }
        let playing = isPlaying(key) ?? false
        let position: Double?
        if let pendingSeek, pendingSeek.key == key {
            position = pendingSeek.seconds + (playing ? max(0, now.timeIntervalSince(pendingSeek.at)) * (system.playbackRate ?? 1) : 0)
        } else {
            position = system.elapsed(at: now)
        }
        guard let elapsed = position, elapsed.isFinite else { return nil }
        return IslandMusicProgress(elapsed: min(max(0, elapsed), duration), duration: duration, playing: playing,
                                   seekable: canSeek(key))
    }

    /// The bar can be dragged: the player lists "change playback position", its duration is
    /// known, and no seek or send has failed this session.
    func canSeek(_ key: String) -> Bool {
        guard commands != nil, !sendFailed, !seekFailed, let system = systemState(for: key), system.duration != nil,
              system.commands?.contains(IslandMediaRequest.seekCommandID) == true else { return false }
        return true
    }

    /// Seeks the face of `key` to `fraction` (0...1) of the track; the bar moves at once.
    func seek(_ key: String, toFraction fraction: Double) {
        guard canSeek(key), let duration = systemState(for: key)?.duration, fraction.isFinite else { return }
        let seconds = min(max(0, fraction), 1) * duration
        pendingSeek = (key, seconds, now())
        pendingSeekToken = scheduler?.schedule(after: Self.optimisticSeconds) { [weak self] in
            self?.pendingSeekToken = nil
            self?.clearPendingSeek()
        }
        commands?.press(.seek(micros: Int64((seconds * 1_000_000).rounded())), for: key, control: nil)
    }

    private func clearPendingSeek() {
        if pendingSeek != nil { pendingSeek = nil }
        pendingSeekToken = nil
    }

    // MARK: Words

    /// What VoiceOver reads for the music face: "Playing <title> by <artist> on <app>" with what
    /// is known, "Paused …" while paused. Pure.
    nonisolated static func spokenLabel(title: String?, artist: String?, app: String?, playing: Bool) -> String {
        var words = playing ? "Playing" : "Paused"
        if let title, !title.isEmpty { words += " \(title)" }
        if let artist, !artist.isEmpty { words += " by \(artist)" }
        if let app, !app.isEmpty, title?.isEmpty == false || artist?.isEmpty == false { words += " on \(app)" }
        return words
    }
}

/// A plain key, not `@Entry`: the Command Line Tools have no SwiftUI macro plugin.
private struct IslandNowPlayingKey: EnvironmentKey {
    static let defaultValue: IslandNowPlayingDetails? = nil
}

extension EnvironmentValues {
    /// The music face's track details (`IslandContentModel.nowPlaying`), for the cover and the bars.
    var islandNowPlaying: IslandNowPlayingDetails? {
        get { self[IslandNowPlayingKey.self] }
        set { self[IslandNowPlayingKey.self] = newValue }
    }
}

/// The expanded card's progress: what the bar and the two times show. Pure.
struct IslandMusicProgress: Sendable, Equatable {
    var elapsed: Double
    var duration: Double
    var playing: Bool
    var seekable: Bool

    var fraction: Double { duration > 0 ? min(max(elapsed / duration, 0), 1) : 0 }
    var elapsedText: String { Self.clock(elapsed) }
    var remainingText: String { "-" + Self.clock(max(0, duration - elapsed)) }

    /// "0:07", "3:25", "1:02:03": whole seconds, rounded down.
    static func clock(_ seconds: Double) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds)) : 0
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
