import Foundation
import QalmCore

/// The three classes of 6.4 rule 1, in order: urgent beats transient beats ongoing.
enum IslandClass: Int, Sendable, Comparable {
    case urgent = 0, transient, ongoing

    static func < (lhs: IslandClass, rhs: IslandClass) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Where an activity stands in the ranking table of 6.4. The Island owns this table; a feature
/// cannot promote itself (spec 3.4), so `Activity.urgency` counts only for the table's urgent IDs
/// and for notices.
struct IslandRank: Sendable, Equatable {
    var islandClass: IslandClass
    /// Lower wins within a class (rule 2). Urgent rows are U1 = 1, U2 = 2, U3 = 3.
    var rank: Int
    /// `keepAwake.active` and friends: a badge only, unless nothing else is live.
    var badgeOnly: Bool
    /// `notice.*` (from `NoticeCenter`) and `.notice` transients such as `ambient.alert`: shown as
    /// a transient and the tray opens by itself once.
    var isNotice: Bool
    /// `clipboard.captured` and `windows.snapped`: at most one per 2 s with a counter (rule 7).
    var isRateLimited: Bool
    /// The mic and camera: always hold a badge slot when not primary (rule 4).
    var isPrivacy: Bool
    /// Ranks 7 and 8 are suppressed in Focus when `island.quietInFocus` is on (rule 9).
    var isQuietInFocus: Bool { islandClass != .urgent && (rank == 7 || rank == 8) }
}

enum IslandRanking {
    /// Rank given to badge-only activities and to an action-less notice once its transient has run.
    static let badgeOnlyRank = 12
    /// Rank of a notice's own transient: above every other transient.
    static let noticeRank = 0

    struct Row: Sendable {
        let prefix: String
        let rank: Int
        let urgent: Bool
        let badgeOnly: Bool
        init(_ prefix: String, _ rank: Int, urgent: Bool = false, badgeOnly: Bool = false) {
            self.prefix = prefix
            self.rank = rank
            self.urgent = urgent
            self.badgeOnly = badgeOnly
        }
    }

    /// The table of 6.4, keyed by ID prefix: an ID matches a row when it equals the prefix or
    /// continues it after a dot (`timer.finished.<id>`, `timer.running.pomodoro`).
    static let table: [Row] = [
        Row("timer.finished", 1, urgent: true),                // U1, QalmTime
        Row("power.critical", 2, urgent: true),                // U2, Island source
        Row("autopilot.needsYou", 3, urgent: true),            // U3
        Row("automation.confirm", 3, urgent: true),            // U3
        Row("power.plug", 1),
        Row("power.charging", 1),
        Row("power.lowPower", 1),
        Row("audio.volume", 2),
        Row("audio.route", 2),
        Row("display.brightness", 2),                          // IslandBrightnessSource (passive readout)
        Row("audio.micMute", 2),
        Row("privacy.mic", 3),
        Row("privacy.camera", 3),
        Row("privacy.call", 3),                                // a call: one app with mic and camera
        // Rank 4 (`media.nowPlaying` in the spec) is left empty: the media player playing sound
        // ranks below timers and Claude/tasks, at 9 (row below).
        Row("timer.running", 5),
        Row("stopwatch.running", 5),
        Row("autopilot.running", 6),
        Row("autopilot.done", 6),
        Row("automation.ran", 6),
        Row("claude.streaming", 6),
        Row("claude.done", 6),
        Row("clipboard.captured", 7),
        Row("windows.snapped", 8),
        Row("bluetooth.connected", 9),
        // `media.nowPlaying.<bundle id>` (IslandMediaSource; no track names, no Apple events or
        // MediaRemote, open point 4): ongoing, below timers (5) and Claude/tasks (6), above
        // calendar and Focus, and never quieted in Focus (ranks 7 and 8 are).
        Row("media.nowPlaying", 9),
        Row("calendar.next", 10),
        Row("calendar.soon", 10),
        Row("focus.active", 11),
        Row("keepAwake.active", badgeOnlyRank, badgeOnly: true),
        Row("mic.muted", badgeOnlyRank, badgeOnly: true),
        Row("dim.active", badgeOnlyRank, badgeOnly: true),
        Row("automations.paused", badgeOnlyRank, badgeOnly: true),
        // The IDs the merged feature targets actually post, where they differ from the spec's names.
        // QalmAutopilotUI: a plan card awaiting approval. Ongoing, not urgent: an urgent item
        // holds every transient back, so an unanswered plan would freeze the Island.
        Row("autopilot.plan", 3),
        Row("claude.ask", 6),                                  // QalmClaude `claude.ask` verb result
        Row("windows.layout", 8),                              // QalmWindows: a layout was applied
        Row("telemetry.networkTest", 6),                       // QalmTelemetry: network test progress
        Row("control.keepAwake", badgeOnlyRank, badgeOnly: true),
        Row("control.micMuted", badgeOnlyRank, badgeOnly: true),
        Row("control.dim", badgeOnlyRank, badgeOnly: true),
        Row("automation.paused", badgeOnlyRank, badgeOnly: true),
    ]

    static let rateLimitedPrefixes = ["clipboard.captured", "windows.snapped"]

    /// Default rank for an ID the table does not know, by kind.
    static func defaultRank(for kind: ActivityKind) -> Int {
        switch kind {
        case .power: 1
        case .audio, .brightness: 2
        case .privacy: 3
        case .nowPlaying: 9
        case .timer: 5
        case .claude, .autopilot, .automation: 6
        case .clipboard, .capture: 7
        case .windowSnap: 8
        case .bluetooth, .network: 9
        case .calendar: 10
        case .focus: 11
        case .keepAwake: badgeOnlyRank
        case .notice: noticeRank
        }
    }

    static func matches(_ id: String, prefix: String) -> Bool {
        id == prefix || id.hasPrefix(prefix + ".")
    }

    static func row(for id: String) -> Row? {
        // Longest prefix first, so a more specific row would win over a general one.
        table.filter { matches(id, prefix: $0.prefix) }.max { $0.prefix.count < $1.prefix.count }
    }

    static func isNoticeID(_ id: String) -> Bool { matches(id, prefix: "notice") }

    static func rank(of activity: Activity) -> IslandRank {
        let id = activity.id
        let notice = isNoticeID(id) || activity.kind == .notice
        let limited = rateLimitedPrefixes.contains { matches(id, prefix: $0) }
        let privacy = activity.kind == .privacy || matches(id, prefix: "privacy")
        if let row = row(for: id) {
            let cls: IslandClass = row.urgent ? .urgent : (activity.lifetime == .ongoing ? .ongoing : .transient)
            return IslandRank(islandClass: cls, rank: row.rank, badgeOnly: row.badgeOnly, isNotice: false,
                              isRateLimited: limited, isPrivacy: privacy)
        }
        if notice {
            // Notices may be urgent (NoticeCenter passes the notice's urgency through).
            let cls: IslandClass = activity.urgency == .urgent ? .urgent
                : (activity.lifetime == .ongoing ? .ongoing : .transient)
            // A notice with buttons waits for an answer, so it stays primary (not a badge) until
            // it is answered; one without any is only a badge once its transient has run.
            let awaitsAnswer = cls == .ongoing && !activity.actions.isEmpty
            let rank = cls == .urgent ? 4 : (cls == .ongoing ? (awaitsAnswer ? noticeRank : badgeOnlyRank) : noticeRank)
            return IslandRank(islandClass: cls, rank: rank, badgeOnly: cls == .ongoing && !awaitsAnswer, isNotice: true,
                              isRateLimited: false, isPrivacy: false)
        }
        // Unknown ID: class by lifetime, never urgent (a feature cannot promote itself).
        let cls: IslandClass = activity.lifetime == .ongoing ? .ongoing : .transient
        let rank = defaultRank(for: activity.kind)
        return IslandRank(islandClass: cls, rank: rank, badgeOnly: rank == badgeOnlyRank, isNotice: false,
                          isRateLimited: limited, isPrivacy: privacy)
    }
}
