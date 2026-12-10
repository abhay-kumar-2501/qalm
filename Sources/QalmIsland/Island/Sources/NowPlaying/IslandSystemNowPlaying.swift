import CryptoKit
import Foundation

// The system's Now Playing, for ANY app macOS reports (a browser tab, Spotify, Music, Podcasts,
// VLC...): what the bundled mediaremote-adapter's `stream` prints, one JSON object per line
// (`{"type":"data","diff":<bool>,"payload":{...}}`). Everything here is pure and runs off the
// main thread; the stream's bytes are untrusted input (any web page can set a title), shown only
// as plain text and never logged, stored or sent anywhere:
// - lines that are not JSON data objects are ignored;
// - a line longer than `maxLineBytes` is dropped whole (never buffered past the cap);
// - only known keys are read, each checked for its type and range: text is trimmed, stripped of
//   control characters and cut to `maxTextLength`; bundle IDs must look like bundle IDs; times
//   must be finite and sane (infinite or NaN durations are dropped); the command list is capped;
// - cover bytes are capped at `maxArtworkBytes` before and after base64 decoding, keyed by their
//   SHA-256, and handed on only when the key changes (then dropped: never kept here).

/// A transport command, as MediaRemote numbers it (the adapter's `send <id>`).
enum IslandMediaCommand: Int, Sendable, CaseIterable {
    case play = 0
    case pause = 1
    case togglePlayPause = 2
    case nextTrack = 4
    case previousTrack = 5
}

/// What one adapter process is asked to do: `send <id>` or `seek <microseconds>`.
enum IslandMediaRequest: Sendable, Equatable {
    case command(IslandMediaCommand)
    /// A position in microseconds, from 0 to the track's duration.
    case seek(micros: Int64)

    /// The adapter function and its one integer parameter (never a path, an option or `test`).
    var arguments: [String] {
        switch self {
        case .command(let command): ["send", String(command.rawValue)]
        case .seek(let micros): ["seek", String(max(0, micros))]
        }
    }

    /// MediaRemote's "change playback position" command: a player that lists it can be seeked.
    static let seekCommandID = 24
}

/// A transport button the music face can offer.
enum IslandMediaControl: Sendable, Equatable, Hashable {
    case previous
    case playPause
    case next

    /// The buttons in reading order.
    static let ordered: [IslandMediaControl] = [.previous, .playPause, .next]
}

/// What the system reports as Now Playing (the "elected" player only), after sanitizing.
struct IslandSystemNowPlaying: Sendable, Equatable {
    var bundleID: String?
    /// The app a helper plays for (a browser's media session, a WebKit process).
    var parentBundleID: String?
    var title: String?
    var artist: String?
    var album: String?
    var playing: Bool?
    var playbackRate: Double?
    /// Seconds; finite and positive, else nil.
    var duration: Double?
    /// Seconds played at `timestamp`.
    var elapsed: Double?
    var timestamp: Date?
    /// The commands the player has enabled now; nil when the system did not say (no buttons).
    var commands: Set<Int>?
    /// The current cover's identity (a prefix of its bytes' SHA-256); nil: no cover.
    var artworkKey: String?

    /// Something is playing (or paused) and has a title: the adapter's own mandatory keys.
    var isMedia: Bool { title != nil && playing != nil }

    /// The apps this session may belong to: its own, the one it plays for, and the app a helper
    /// is named after (`com.google.Chrome.helper` → `com.google.Chrome`).
    var apps: [String] {
        var out: [String] = []
        for id in [parentBundleID, bundleID].compactMap({ $0 }) {
            for candidate in [id, IslandMediaSource.owningApp(id)] where !out.contains(candidate) { out.append(candidate) }
        }
        return out
    }

    /// The elapsed time now, extrapolated from `elapsed` at `timestamp` while playing, clamped to
    /// 0...duration. Pure (nothing ticks: a view asks when it draws).
    func elapsed(at now: Date) -> Double? {
        guard let elapsed else { return nil }
        var value = elapsed
        if playing == true, let timestamp {
            value += (playbackRate ?? 1) * max(0, now.timeIntervalSince(timestamp))
        }
        if let duration { value = min(value, duration) }
        return max(0, value)
    }

    /// The command a play/pause press sends: the explicit `play` or `pause` for the state the
    /// press asks for when the player lists it (idempotent: a send that timed out but completed
    /// late, then retried, cannot flip the player twice). A player that lists only the toggle gets
    /// the toggle (an explicit command would be refused); nil when it offers none of them.
    static func playPauseCommand(commands: Set<Int>?, playing: Bool) -> IslandMediaCommand? {
        guard let commands else { return nil }
        let explicit: IslandMediaCommand = playing ? .pause : .play
        if commands.contains(explicit.rawValue) { return explicit }
        if commands.contains(IslandMediaCommand.togglePlayPause.rawValue) { return .togglePlayPause }
        return nil
    }

    /// The command behind a button, given what the player has enabled; nil: not offered. Pure.
    static func command(for control: IslandMediaControl, commands: Set<Int>?, playing: Bool) -> IslandMediaCommand? {
        guard let commands else { return nil }
        switch control {
        case .playPause: return playPauseCommand(commands: commands, playing: playing)
        case .next: return commands.contains(IslandMediaCommand.nextTrack.rawValue) ? .nextTrack : nil
        case .previous: return commands.contains(IslandMediaCommand.previousTrack.rawValue) ? .previousTrack : nil
        }
    }
}

/// Splits the stream into lines and folds each into the current state. Not thread-safe: one
/// owner (the stream's reader) calls it, off the main thread.
struct IslandNowPlayingParser: Sendable {
    /// Longest line kept; a longer one (a huge cover) is dropped whole.
    static let maxLineBytes = 16 * 1024 * 1024
    /// Largest cover, in decoded bytes (`IslandArtworkLoader` then thumbnails it).
    static let maxArtworkBytes = 6 * 1024 * 1024
    static let maxTextLength = 256
    static let maxCommands = 64
    /// A week: anything longer is not a track (or a live stream reporting nonsense).
    static let maxSeconds: Double = 7 * 24 * 3600

    /// One applied line: the state after it, and the cover's bytes when the cover changed.
    struct Update: Sendable, Equatable {
        var state: IslandSystemNowPlaying
        var artwork: Data?
    }

    private var buffer = Data()
    private var discarding = false
    private(set) var state = IslandSystemNowPlaying()
    /// Lines dropped: too long, not JSON, or not a data object (tests, diagnostics).
    private(set) var droppedLines = 0

    init() {}

    /// Feeds raw bytes; returns one update per complete, valid line.
    mutating func feed(_ chunk: Data) -> [Update] {
        lines(chunk).compactMap { apply(line: $0) }
    }

    /// Complete lines in `chunk` (the rest waits for its newline). Never holds more than
    /// `maxLineBytes`: a longer line is skipped up to its newline.
    mutating func lines(_ chunk: Data) -> [Data] {
        var out: [Data] = []
        var rest = chunk[chunk.startIndex...]
        while let newline = rest.firstIndex(of: 0x0A) {
            let piece = rest[rest.startIndex..<newline]
            if discarding {
                discarding = false
                droppedLines += 1
            } else if buffer.count + piece.count > Self.maxLineBytes {
                buffer = Data()
                droppedLines += 1
            } else {
                buffer.append(piece)
                if buffer.last == 0x0D { buffer.removeLast() }
                if !buffer.isEmpty { out.append(buffer) }
                buffer = Data()
            }
            rest = rest[rest.index(after: newline)...]
        }
        if !rest.isEmpty, !discarding {
            if buffer.count + rest.count > Self.maxLineBytes {
                buffer = Data()
                discarding = true
            } else {
                buffer.append(rest)
            }
        }
        return out
    }

    /// Folds one line into the state: a full payload replaces it, a diff changes only the keys it
    /// names (null removes one). nil: the line was not valid (and nothing changed).
    mutating func apply(line: Data) -> Update? {
        guard line.count <= Self.maxLineBytes,
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              object["type"] as? String == "data",
              let payload = object["payload"] as? [String: Any] else {
            droppedLines += 1
            return nil
        }
        let diff = Self.bool(object["diff"]) ?? false
        let previous = state
        var next = diff ? state : IslandSystemNowPlaying()
        var artwork: Data?

        func has(_ key: String) -> Bool { payload[key] != nil }
        if has("bundleIdentifier") { next.bundleID = Self.bundleID(payload["bundleIdentifier"]) }
        if has("parentApplicationBundleIdentifier") {
            next.parentBundleID = Self.bundleID(payload["parentApplicationBundleIdentifier"])
        }
        if has("title") { next.title = Self.text(payload["title"]) }
        if has("artist") { next.artist = Self.text(payload["artist"]) }
        if has("album") { next.album = Self.text(payload["album"]) }
        if has("playing") { next.playing = Self.bool(payload["playing"]) }
        if has("playbackRate") { next.playbackRate = Self.number(payload["playbackRate"], in: -64...64) }
        if has("durationMicros") {
            next.duration = Self.number(payload["durationMicros"], in: 1...(Self.maxSeconds * 1e6)).map { $0 / 1e6 }
        }
        if has("elapsedTimeMicros") {
            next.elapsed = Self.number(payload["elapsedTimeMicros"], in: 0...(Self.maxSeconds * 1e6)).map { $0 / 1e6 }
        }
        if has("timestampEpochMicros") {
            // 2000-01-01 ... 2100-01-01.
            next.timestamp = Self.number(payload["timestampEpochMicros"], in: 946_684_800e6...4_102_444_800e6)
                .map { Date(timeIntervalSince1970: $0 / 1e6) }
        }
        if has("supportedCommands") { next.commands = Self.commands(payload["supportedCommands"]) }
        if has("artworkData") {
            if let bytes = Self.artwork(payload["artworkData"]) {
                let key = Self.artworkKey(bytes)
                next.artworkKey = key
                if key != previous.artworkKey { artwork = bytes }
            } else {
                next.artworkKey = nil
            }
        } else if !diff {
            next.artworkKey = nil
        }
        state = next
        return Update(state: next, artwork: artwork)
    }

    // MARK: Checks (pure)

    /// A JSON boolean (never a number posing as one).
    static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// A finite JSON number (never a boolean) inside `range`.
    static func number(_ value: Any?, in range: ClosedRange<Double>) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, range.contains(double) else { return nil }
        return double
    }

    /// Control characters (Cc), line breaks and the bidi controls (U+202A to 202E, U+2066 to 2069, U+200E, U+200F, U+061C)
    /// are replaced; joiners (ZWJ, ZWNJ) stay, emoji sequences and Persian words need them.
    static func isStripped(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control || CharacterSet.newlines.contains(scalar)
            || (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
            || scalar.value == 0x200E || scalar.value == 0x200F || scalar.value == 0x061C
    }

    /// Display text: trimmed, control characters as spaces, at most `maxTextLength` characters.
    static func text(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let cleaned = String(String.UnicodeScalarView(raw.unicodeScalars.prefix(Self.maxTextLength * 4).map { scalar in
            Self.isStripped(scalar) ? " " : scalar
        }))
        let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(Self.maxTextLength))
    }

    /// A reverse-DNS bundle ID: ASCII letters, digits, `.`, `-`, `_`; at most 255 characters.
    static func bundleID(_ value: Any?) -> String? {
        guard let raw = value as? String, (1...255).contains(raw.utf8.count), raw.first != ".",
              raw.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) })
        else { return nil }
        return raw
    }

    /// The enabled commands: `[{"id": n, "enabled": true}, ...]`, at most `maxCommands` read.
    static func commands(_ value: Any?) -> Set<Int>? {
        guard let list = value as? [Any] else { return nil }
        var out: Set<Int> = []
        for item in list.prefix(Self.maxCommands) {
            guard let entry = item as? [String: Any], let id = number(entry["id"], in: 0...1023),
                  id == id.rounded(), bool(entry["enabled"]) == true else { continue }
            out.insert(Int(id))
        }
        return out
    }

    /// The cover's bytes: base64 within the cap, decoding to at most `maxArtworkBytes`.
    static func artwork(_ value: Any?) -> Data? {
        guard let text = value as? String, !text.isEmpty, text.utf8.count <= (Self.maxArtworkBytes / 3 + 1) * 4,
              let data = Data(base64Encoded: text), !data.isEmpty, data.count <= Self.maxArtworkBytes else { return nil }
        return data
    }

    /// The cover's key: the first 16 bytes of its SHA-256, in hex.
    static func artworkKey(_ data: Data) -> String {
        "np:" + SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
