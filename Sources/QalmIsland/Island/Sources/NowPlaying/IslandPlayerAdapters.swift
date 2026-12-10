import AppKit
import Foundation
import QalmCore
import Synchronization

// Optional richer adapters for the music face (user requirement 2, "music art"). The universal
// path stays `IslandMediaSource` (any app the system reports playing: its icon and the bars); an
// adapter only adds the current track's title, artist, play state and cover for a player whose
// AppleScript dictionary offers them. Two exist: Spotify and Music. Each runs only while its
// player is the one the Island shows, only when the player says something changed (its
// distributed notification), and always off the main thread (`AppleScriptLane`).

/// What a player reports about its current track.
struct IslandTrackInfo: Sendable, Equatable {
    enum State: Sendable, Equatable { case playing, paused, stopped }

    /// Where the cover comes from.
    enum Artwork: Sendable, Equatable {
        /// A URL the player gives (Spotify): fetched under `IslandArtworkLoader`'s rules.
        case url(String)
        /// The image bytes the player hands over (Music).
        case data(Data)
        /// Unchanged since the last read (the player was asked to skip the bytes).
        case unchanged
    }

    var state: State
    var title: String?
    var artist: String?
    /// Identifies the cover (the URL, or the track's persistent ID): one key, one cached image.
    var artworkKey: String?
    var artwork: Artwork?
}

/// One value of a script's result list.
enum IslandScriptField: Sendable, Equatable {
    case text(String)
    case data(Data)

    var text: String? {
        if case .text(let value) = self { return value.isEmpty ? nil : value }
        return nil
    }
}

/// What running an adapter's script came to.
enum IslandScriptOutcome: Sendable, Equatable {
    /// The script's result list (empty: the player was not running when the script checked).
    case fields([IslandScriptField])
    /// The player is not running (checked right before the event; nothing was sent).
    case notRunning
    /// Automation was refused (-1743).
    case denied
    /// Anything else: a timeout, no current track, a cancelled read. The last details stay.
    case failed
}

/// Runs an adapter's AppleScript against `bundleID`.
protocol IslandScriptRunning: Sendable {
    func run(_ source: String, bundleID: String) async -> IslandScriptOutcome
}

/// A player with a richer dictionary than the system's Now Playing signal.
protocol IslandPlayerAdapter: Sendable {
    var bundleID: String { get }
    /// The distributed notification the player posts when its track or state changes.
    var changeNotification: Notification.Name { get }
    /// Hosts (and their subdomains) a cover URL from this player may be fetched from; empty: none.
    var artworkHosts: Set<String> { get }
    /// The script that reads the current track; `knownArtworkKey` lets it skip cover bytes it already sent.
    func script(knownArtworkKey: String?) -> String
    /// The script's fields as a track; nil when they say nothing usable.
    func parse(_ fields: [IslandScriptField], knownArtworkKey: String?) -> IslandTrackInfo?
    /// The script that runs a transport button (the fallback when the system route cannot);
    /// nil: this player has none. It never launches the player.
    /// Play/pause is never a toggle: `play` is the state to reach (true: play, false: pause), so a
    /// command that completes late and is then retried cannot flip the player twice.
    func commandScript(_ control: IslandMediaControl, play: Bool) -> String?
}

extension IslandPlayerAdapter {
    func commandScript(_ control: IslandMediaControl, play: Bool) -> String? { nil }

    /// `verb` sent to the player only while it runs; returns a one-item list (a success).
    static func transportScript(bundleID: String, _ control: IslandMediaControl, play: Bool) -> String {
        let verb = switch control {
        case .playPause: play ? "play" : "pause"
        case .next: "next track"
        case .previous: "previous track"
        }
        return """
        if application id "\(bundleID)" is running then
            tell application id "\(bundleID)" to \(verb)
            return {"ok"}
        end if
        return {}
        """
    }

    static func state(_ text: String?) -> IslandTrackInfo.State? {
        switch text?.lowercased() {
        case "playing", "fast forwarding", "rewinding": .playing
        case "paused": .paused
        case "stopped": .stopped
        default: nil
        }
    }
}

/// Spotify: `player state`, and the current track's `name`, `artist` and `artwork url`.
struct SpotifyAdapter: IslandPlayerAdapter {
    var bundleID: String { "com.spotify.client" }
    var changeNotification: Notification.Name { Notification.Name("com.spotify.client.PlaybackStateChanged") }
    /// Spotify's image CDN (`i.scdn.co`).
    var artworkHosts: Set<String> { ["scdn.co"] }

    func commandScript(_ control: IslandMediaControl, play: Bool) -> String? {
        Self.transportScript(bundleID: bundleID, control, play: play)
    }

    func script(knownArtworkKey: String?) -> String {
        """
        if application id "com.spotify.client" is running then
            tell application id "com.spotify.client"
                set s to (player state as text)
                if s is "stopped" then return {s}
                set t to current track
                set n to ""
                set a to ""
                set u to ""
                try
                    set n to name of t
                end try
                try
                    set a to artist of t
                end try
                try
                    set u to artwork url of t
                end try
                return {s, n, a, u}
            end tell
        end if
        return {}
        """
    }

    func parse(_ fields: [IslandScriptField], knownArtworkKey: String?) -> IslandTrackInfo? {
        guard let state = Self.state(fields.first?.text) else { return nil }
        guard state != .stopped else { return IslandTrackInfo(state: .stopped) }
        let url = fields.count > 3 ? fields[3].text : nil
        return IslandTrackInfo(state: state, title: fields.count > 1 ? fields[1].text : nil,
                               artist: fields.count > 2 ? fields[2].text : nil,
                               artworkKey: url, artwork: url.map { .url($0) })
    }
}

/// Music: `player state`, and the current track's `name`, `artist`, `persistent ID` and the raw
/// data of its first artwork (only when the track changed: the bytes are not sent twice).
struct MusicAdapter: IslandPlayerAdapter {
    var bundleID: String { "com.apple.Music" }
    var changeNotification: Notification.Name { Notification.Name("com.apple.Music.playerInfo") }
    /// Music hands over the cover's bytes; nothing is fetched.
    var artworkHosts: Set<String> { [] }

    func commandScript(_ control: IslandMediaControl, play: Bool) -> String? {
        Self.transportScript(bundleID: bundleID, control, play: play)
    }

    /// The key a persistent ID is cached under.
    static func key(_ persistentID: String) -> String { "music:" + persistentID }

    func script(knownArtworkKey: String?) -> String {
        // Persistent IDs are hex; anything else is dropped so the script stays a plain literal.
        let known = knownArtworkKey.map { String($0.dropFirst("music:".count).filter(\.isHexDigit)) } ?? ""
        return """
        if application id "com.apple.Music" is running then
            tell application id "com.apple.Music"
                set s to (player state as text)
                if s is "stopped" then return {s}
                set t to current track
                set n to ""
                set a to ""
                set p to ""
                set d to ""
                try
                    set n to name of t
                end try
                try
                    set a to artist of t
                end try
                try
                    set p to persistent ID of t
                end try
                if p is not "\(known)" then
                    try
                        if (count of artworks of t) > 0 then set d to raw data of artwork 1 of t
                    end try
                end if
                return {s, n, a, p, d}
            end tell
        end if
        return {}
        """
    }

    func parse(_ fields: [IslandScriptField], knownArtworkKey: String?) -> IslandTrackInfo? {
        guard let state = Self.state(fields.first?.text) else { return nil }
        guard state != .stopped else { return IslandTrackInfo(state: .stopped) }
        let key = (fields.count > 3 ? fields[3].text : nil).map(Self.key)
        var artwork: IslandTrackInfo.Artwork?
        if fields.count > 4, case .data(let data) = fields[4], !data.isEmpty {
            artwork = .data(data)
        } else if let key, key == knownArtworkKey {
            artwork = .unchanged
        }
        return IslandTrackInfo(state: state, title: fields.count > 1 ? fields[1].text : nil,
                               artist: fields.count > 2 ? fields[2].text : nil,
                               artworkKey: artwork == nil ? nil : key, artwork: artwork)
    }
}

// MARK: - Live

/// Runs the adapters' scripts on `AppleScriptLane` (the one serial queue every `NSAppleScript`
/// in qalm runs on, never main), each inside a short timeout so a stuck player never holds the
/// lane. A read cancelled before its turn never runs. Right before the event the player is
/// checked to still run (an Apple event to an app that quit would launch it). Compiled scripts
/// are kept on the lane (Spotify's never changes; Music's changes per track).
struct LiveIslandScriptRunner: IslandScriptRunning {
    nonisolated static let timeout = 3
    /// Scripts this process ran (tests assert it never moves).
    nonisolated static let runs = Mutex(0)
    /// Compiled scripts by source. Touched only on the lane (its serial queue guards it).
    private nonisolated(unsafe) static var compiled: [String: NSAppleScript] = [:]
    private nonisolated static let compiledCapacity = 4

    func run(_ source: String, bundleID: String) async -> IslandScriptOutcome {
        Self.runs.withLock { $0 += 1 }
        let script = AppleScriptLane.wrapped(source, timeout: Self.timeout)
        let outcome = await AppleScriptLane.perform { () -> IslandScriptOutcome in
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { return .notRunning }
            let compiled: NSAppleScript
            if let hit = Self.compiled[script] {
                compiled = hit
            } else {
                guard let made = NSAppleScript(source: script) else { return .failed }
                if Self.compiled.count >= Self.compiledCapacity { Self.compiled.removeAll() }
                Self.compiled[script] = made
                compiled = made
            }
            var error: NSDictionary?
            let result = compiled.executeAndReturnError(&error)
            if let error {
                switch (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue {
                case -1743: return .denied
                case -600, -609: return .notRunning   // procNotFound, connectionInvalid: it quit meanwhile
                default: return .failed
                }
            }
            return .fields(Self.fields(result))
        }
        return outcome ?? .failed
    }

    /// A result descriptor as fields: a list's items, or the one value. Text stays text; any other
    /// type (raw data, PNG, JPEG, TIFF) is its bytes.
    nonisolated static func fields(_ descriptor: NSAppleEventDescriptor) -> [IslandScriptField] {
        guard descriptor.descriptorType == typeAEList else { return [field(descriptor)] }
        guard descriptor.numberOfItems > 0 else { return [] }
        return (1...descriptor.numberOfItems).compactMap { descriptor.atIndex($0).map(field) }
    }

    private nonisolated static func field(_ item: NSAppleEventDescriptor) -> IslandScriptField {
        let textTypes: Set<DescType> = [typeUnicodeText, typeUTF8Text, typeChar, typeUTF16ExternalRepresentation]
        if textTypes.contains(item.descriptorType) { return .text(item.stringValue ?? "") }
        return .data(item.data)
    }
}
