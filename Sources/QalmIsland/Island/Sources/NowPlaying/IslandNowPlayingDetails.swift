import Foundation
import Observation
import QalmCore
import SwiftUI

/// The current track of the player the Island shows, when an optional adapter can read it: title,
/// artist, play state and cover. The music face reads it; without it (any other player, no
/// permission, nothing read yet) the face is the generic one: the app's icon and its tint.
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
    @ObservationIgnored private var readAgain = false
    /// Reads finished (tests).
    @ObservationIgnored private(set) var reads = 0

    init(adapters: [any IslandPlayerAdapter], runner: any IslandScriptRunning, permission: any IslandAutomationPermission,
         notifications: any IslandPlayerNotifying, fetcher: any IslandArtworkFetching) {
        var byID: [String: any IslandPlayerAdapter] = [:]
        for adapter in adapters { byID[adapter.bundleID] = adapter }
        self.adapters = byID
        self.runner = runner
        self.permission = permission
        self.notifications = notifications
        loader = IslandArtworkLoader(fetcher: fetcher)
    }

    /// The optional adapters: Spotify and Music. No other app is named anywhere.
    nonisolated static let liveAdapters: [any IslandPlayerAdapter] = [SpotifyAdapter(), MusicAdapter()]
    /// Players whose music face draws a cover (and is planned at the cover's width); every other
    /// player keeps its icon at the usual size.
    nonisolated static let coverBundleIDs: Set<String> = Set(liveAdapters.map(\.bundleID))

    /// How many live details this process has made (Apple events, TCC, network); the tests
    /// assert it never moves.
    static var liveCreated = 0

    /// The app's live details: Spotify and Music.
    static func live() -> IslandNowPlayingDetails {
        liveCreated += 1
        return IslandNowPlayingDetails(adapters: liveAdapters, runner: LiveIslandScriptRunner(),
                                permission: LiveIslandAutomationPermission(),
                                notifications: LiveIslandPlayerNotifications(), fetcher: LiveIslandArtworkFetcher())
    }

    /// The details for `bundleID`'s face (nil for any other app).
    func detail(for bundleID: String?) -> Detail? {
        guard let bundleID, let detail, detail.bundleID == bundleID else { return nil }
        return detail
    }

    /// Whether `bundleID` has an adapter.
    func hasAdapter(_ bundleID: String) -> Bool { adapters[bundleID] != nil }

    /// The Island shows `bundleID` now (nil: nothing). Idempotent.
    func follow(_ bundleID: String?) {
        let target = bundleID.flatMap { adapters[$0] == nil ? nil : $0 }
        guard target != followed else { return }
        reset()
        notificationToken = nil
        permitted = nil
        failedArtKeys = []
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
        // The cover the player already handed over (or that is loading or failed): not sent again.
        let knownKey = artKey
        let runner = runner, permission = permission
        reading = Task { [weak self] in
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
            let info = await Self.read(adapter, runner: runner, knownArtworkKey: knownKey)
            guard self.generation == generation else { return }
            self.apply(info, bundleID: bundleID)
            self.finishRead(generation)
        }
    }

    /// The cover key of the current track (requested: loaded, loading or failed).
    @ObservationIgnored private var artKey: String?
    @ObservationIgnored private var artLoad: Task<Void, Never>?
    /// Covers that could not be had this follow: never fetched or decoded again.
    @ObservationIgnored private var failedArtKeys: Set<String> = []

    private func apply(_ info: IslandTrackInfo?, bundleID: String) {
        guard let info, info.state != .stopped else {
            artLoad?.cancel()
            artLoad = nil
            artKey = nil
            if detail != nil { detail = nil }
            return
        }
        let key = info.artworkKey
        // The old cover stays until the new one is ready (then cross-fades), unless the track has
        // no cover at all.
        let art = key == nil ? nil : detail?.art
        let next = Detail(bundleID: bundleID, title: info.title, artist: info.artist, state: info.state, art: art)
        if next != detail { detail = next }
        guard key != artKey else { return }
        artKey = key
        artLoad?.cancel()
        artLoad = nil
        guard let key, let artwork = info.artwork, artwork != .unchanged, !failedArtKeys.contains(key) else {
            if key != nil, var detail { detail.art = nil; self.detail = detail }   // a failed cover: the icon
            return
        }
        let generation = generation, loader = loader
        // Its own task: a slow fetch never delays the next read (a pause shows at once).
        artLoad = Task { [weak self] in
            let art = await Self.loadArt(loader, key: key, artwork: artwork)
            guard let self, self.generation == generation, self.artKey == key else { return }
            self.artLoad = nil
            if art == nil { self.failedArtKeys.insert(key) }
            if var detail = self.detail, detail.bundleID == bundleID, detail.art?.key != art?.key {
                detail.art = art
                self.detail = detail
            }
            self.artLoads += 1
        }
    }

    /// Cover loads finished (tests).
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

    @concurrent nonisolated private static func read(_ adapter: any IslandPlayerAdapter, runner: any IslandScriptRunning,
                                                      knownArtworkKey: String?) async -> IslandTrackInfo? {
        guard let fields = await runner.run(adapter.script(knownArtworkKey: knownArtworkKey)) else { return nil }
        return adapter.parse(fields, knownArtworkKey: knownArtworkKey)
    }

    @concurrent nonisolated private static func loadArt(_ loader: IslandArtworkLoader, key: String,
                                                         artwork: IslandTrackInfo.Artwork) async -> IslandAlbumArt? {
        await loader.art(key: key, artwork: artwork)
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
