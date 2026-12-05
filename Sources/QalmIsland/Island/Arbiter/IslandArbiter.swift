import Foundation
import QalmCore

/// One activity as the Island shows it.
struct IslandEntry: Identifiable {
    var activity: Activity
    var rank: IslandRank
    /// `×N` for rate-limited activities (rule 7); 1 otherwise.
    var count: Int
    var id: String { activity.id }
}

/// What the Island shows right now (6.4 rules 3, 4 and 10).
struct IslandPresentation {
    /// The one activity in the wings; nil while idle.
    var primary: IslandEntry?
    /// Other ongoing (and urgent) activities as badge dots, at most two, in rank order.
    var badges: [IslandEntry]
    /// Transients waiting, best first.
    var queued: [IslandEntry]
    /// Other ongoing activities for the tray, at most three, in rank order.
    var trayRows: [IslandEntry]

    static let idle = IslandPresentation(primary: nil, badges: [], queued: [], trayRows: [])

    var isIdle: Bool { primary == nil }
    var primaryClass: IslandClass? { primary?.rank.islandClass }
}

/// The Island's arbiter: a pure state machine over `(activities, now)` implementing the eleven
/// rules of spec 6.4. It owns no timer; `nextDeadline` says when it next needs `advance(now:)`,
/// so the feature drives it with a single one-shot.
///
/// Transient timing is the arbiter's own: a queued transient's clock starts when it is shown, so
/// the activity bus's expiry (`ActivityEvent.expired`, `seconds` after the post) is ignored for a
/// transient still showing or queued. An `end` (`ActivityEvent.ended`) is an explicit dismissal
/// and is always honoured.
struct IslandArbiter {
    /// Inputs besides the activities (rules 8, 9 and 11).
    struct Config {
        /// `island.quietInFocus`.
        var quietInFocus = true
        /// A Focus is on (`system.focus`, when the hub has it).
        var focusActive = false
        /// Kinds switched off in Settings (`island.kind.<kind>` false).
        var disabledKinds: Set<ActivityKind> = []
        /// No echo (rule 8): kinds whose own surface is on screen (`ActivityPosting.visibleSurfaces`:
        /// the Claude chat panel, the clipboard history, the Autopilot task panel). Applied at post
        /// time for transients and whenever the presentation is computed for ongoing activities.
        var visibleSurfaces: Set<ActivityKind> = []

        func isSurfaceVisible(_ activity: Activity) -> Bool { visibleSurfaces.contains(activity.kind) }
    }

    private struct Ongoing {
        var activity: Activity
        var rank: IslandRank
        var firstPosted: Date
    }

    private struct Urgent {
        var activity: Activity
        var rank: IslandRank
        var posted: Date
        var expires: Date?
    }

    private struct Transient {
        var activity: Activity
        var rank: IslandRank
        /// Last post (a coalesced update restarts it): queue age and recency.
        var lastPosted: Date
        /// The queue age clock restarted here while an urgent item held the queue (nil: from
        /// `lastPosted`). Kept apart so holding a notice never changes the post order.
        var agingFrom: Date? = nil
        var duration: Double
        var shownAt: Date?
        var expires: Date?
        var count: Int
        /// The 8 s transient of a `notice.*` ongoing activity.
        var isNoticeEcho: Bool

        var id: String { activity.id }
        var ageStart: Date { agingFrom ?? lastPosted }
    }

    var config: Config

    private var ongoing: [String: Ongoing] = [:]
    private var urgents: [String: Urgent] = [:]
    private var showing: Transient?
    private var queue: [Transient] = []
    /// An urgent item held the queue at the last evaluation: queued notices do not age meanwhile.
    private var heldByUrgent = false
    /// Start of the current rate-limit window per rate-limited ID.
    private var rateWindows: [String: Date] = [:]
    /// Notice IDs whose transient has run (or is running), so a re-post does not repeat it.
    private var echoedNotices: Set<String> = []
    private var pendingAutoOpen = false

    init(config: Config = Config()) {
        self.config = config
    }

    // MARK: Inputs

    /// A post on the activity bus (`ActivityEvent.posted`).
    mutating func post(_ activity: Activity, now: Date) {
        let rank = IslandRanking.rank(of: activity)
        if isSuppressed(activity, rank: rank) {
            // A suppressed post still replaces nothing visible; an earlier copy goes.
            removeEverywhere(activity.id)
            evaluate(now: now)
            return
        }
        switch rank.islandClass {
        case .urgent:
            var expires: Date?
            if case .transient(let seconds) = activity.lifetime { expires = now.addingTimeInterval(seconds) }
            // An urgent notice always ends: with no lifetime of its own it would hold off every
            // transient until someone answered it.
            if expires == nil, rank.isNotice { expires = now.addingTimeInterval(Notice.urgentExpirySeconds) }
            let posted = urgents[activity.id]?.posted ?? now
            urgents[activity.id] = Urgent(activity: activity, rank: rank, posted: posted, expires: expires)
            // An urgent activity replaces anything at once (rule 5): the showing transient waits.
            if let current = showing {
                showing = nil
                enqueue(current)
            }
        case .ongoing:
            let first = ongoing[activity.id]?.firstPosted ?? now
            ongoing[activity.id] = Ongoing(activity: activity, rank: rank, firstPosted: first)
            if rank.isNotice, !echoedNotices.contains(activity.id) {
                echoedNotices.insert(activity.id)
                var echoRank = rank
                echoRank.islandClass = .transient
                echoRank.rank = IslandRanking.noticeRank
                echoRank.badgeOnly = false
                if !config.focusActive { pendingAutoOpen = true }   // never opens itself in Focus
                arriveTransient(Transient(activity: activity, rank: echoRank, lastPosted: now,
                                          duration: IslandConstants.noticeTransientSeconds,
                                          shownAt: nil, expires: nil, count: 1, isNoticeEcho: true), now: now)
            } else if showing?.id == activity.id {
                showing?.activity = activity
            }
        case .transient:
            guard case .transient(let seconds) = activity.lifetime else { return }
            if rank.isRateLimited, let start = rateWindows[activity.id],
               now.timeIntervalSince(start) < IslandConstants.rateLimitWindow {
                // Rule 7: inside the window an extra post only bumps the counter.
                if showing?.id == activity.id {
                    showing?.count += 1
                } else if let index = queue.firstIndex(where: { $0.id == activity.id }) {
                    queue[index].count += 1
                }
                evaluate(now: now)
                return
            }
            if rank.isRateLimited { rateWindows[activity.id] = now }
            if rank.isNotice, !config.focusActive { pendingAutoOpen = true }   // never opens itself in Focus
            arriveTransient(Transient(activity: activity, rank: rank, lastPosted: now, duration: seconds,
                                      shownAt: nil, expires: nil, count: 1, isNoticeEcho: false), now: now)
        }
        evaluate(now: now)
    }

    /// An end on the activity bus (`ActivityEvent.ended`).
    mutating func end(id: String, now: Date) {
        ongoing.removeValue(forKey: id)
        urgents.removeValue(forKey: id)
        if IslandRanking.isNoticeID(id) {
            // A dismissed notice: its transient goes too, and a later notice with this id shows again.
            echoedNotices.remove(id)
            if showing?.id == id { showing = nil }
            queue.removeAll { $0.id == id }
        } else {
            if showing?.id == id { showing = nil }
            queue.removeAll { $0.id == id }
        }
        evaluate(now: now)
    }

    /// The bus's own clock ran out (`ActivityEvent.expired`). Transients keep the arbiter's
    /// timing (a queued one has not had its turn yet), so only urgent and ongoing records go.
    mutating func expire(id: String, now: Date) {
        ongoing.removeValue(forKey: id)
        urgents.removeValue(forKey: id)
        evaluate(now: now)
    }

    /// Time passed: expiry, dwell, queue aging.
    mutating func advance(now: Date) {
        evaluate(now: now)
    }

    /// Lock or sleep (6.3): transients are discarded; ongoing and urgent ongoing activities stay.
    mutating func discardTransients() {
        showing = nil
        queue.removeAll()
        urgents = urgents.filter { $0.value.expires == nil }
        rateWindows.removeAll()
        pendingAutoOpen = false
    }

    /// Forgets everything (the Island was rebuilt) except which notices already had their echo,
    /// so a notice still on the bus is not replayed after an unlock or wake. `end` and
    /// `forgetEchoes()` are what let a notice show again.
    mutating func reset() {
        ongoing.removeAll()
        urgents.removeAll()
        showing = nil
        queue.removeAll()
        rateWindows.removeAll()
        pendingAutoOpen = false
    }

    /// Also forgets the echoed notices (the feature was switched off, not just suspended).
    mutating func forgetEchoes() {
        echoedNotices.removeAll()
    }

    /// Settings changed: drops what is now switched off or suppressed.
    mutating func update(config: Config, now: Date) {
        self.config = config
        for (id, record) in ongoing where isSuppressed(record.activity, rank: record.rank) { ongoing.removeValue(forKey: id) }
        for (id, record) in urgents where isSuppressed(record.activity, rank: record.rank) { urgents.removeValue(forKey: id) }
        if let current = showing, !current.isNoticeEcho, isSuppressed(current.activity, rank: current.rank) { showing = nil }
        queue = queue.filter { $0.isNoticeEcho || !isSuppressed($0.activity, rank: $0.rank) }
        evaluate(now: now)
    }

    /// True once after a notice arrived (6.4 table, `notice.*`). Only a signal now: the
    /// controller discards it, since no event opens the tray by itself (#99).
    mutating func consumeAutoOpen() -> Bool {
        defer { pendingAutoOpen = false }
        return pendingAutoOpen
    }

    // MARK: Outputs

    /// When `advance(now:)` must next run; nil when nothing is timed.
    var nextDeadline: Date? {
        var dates: [Date] = []
        if let current = showing {
            if let expires = current.expires { dates.append(expires) }
            if let shownAt = current.shownAt, let best = bestQueued(), outranks(best, current) {
                dates.append(shownAt.addingTimeInterval(IslandConstants.minimumDwell))
            }
        }
        dates += queue.map { $0.ageStart.addingTimeInterval(IslandConstants.queueMaxAge) }
        dates += urgents.values.compactMap(\.expires)
        return dates.min()
    }

    /// The Island's content at `now`.
    func presentation() -> IslandPresentation {
        let urgentEntries = urgents.values
            .sorted { $0.rank.rank != $1.rank.rank ? $0.rank.rank < $1.rank.rank : $0.posted > $1.posted }
            .map { IslandEntry(activity: $0.activity, rank: $0.rank, count: 1) }
        let ongoingEntries = ongoing.values
            .filter { !config.isSurfaceVisible($0.activity) }
            .sorted { $0.rank.rank != $1.rank.rank ? $0.rank.rank < $1.rank.rank : $0.firstPosted > $1.firstPosted }
            .map { IslandEntry(activity: $0.activity, rank: $0.rank, count: 1) }
        let showingEntry = showing.map { IslandEntry(activity: $0.activity, rank: $0.rank, count: $0.count) }

        let primary = urgentEntries.first
            ?? showingEntry
            ?? ongoingEntries.first { !$0.rank.badgeOnly }
            ?? ongoingEntries.first
        guard let primary else {
            return IslandPresentation(primary: nil, badges: [], queued: queuedEntries(), trayRows: [])
        }
        let others = (urgentEntries + ongoingEntries).filter { !Self.belongs($0, to: primary) }
        // Rule 4: privacy always holds a badge slot when it is not primary.
        let privacy = others.filter(\.rank.isPrivacy)
        let rest = others.filter { !$0.rank.isPrivacy }
        let badgePicks = Array((privacy + rest).prefix(IslandConstants.maxBadges))
        let badges = others.filter { entry in badgePicks.contains { $0.id == entry.id } }
        return IslandPresentation(primary: primary, badges: badges, queued: queuedEntries(),
                                  trayRows: Array(others.prefix(IslandConstants.maxTrayRows)))
    }

    /// An entry is the primary itself, or its source when the primary is one of its transients
    /// (`privacy.mic.started` belongs to `privacy.mic`).
    private static func belongs(_ entry: IslandEntry, to primary: IslandEntry) -> Bool {
        entry.id == primary.id || primary.id.hasPrefix(entry.id + ".")
    }

    private func queuedEntries() -> [IslandEntry] {
        sortedQueue().map { IslandEntry(activity: $0.activity, rank: $0.rank, count: $0.count) }
    }

    // MARK: Rules

    private func isSuppressed(_ activity: Activity, rank: IslandRank) -> Bool {
        if rank.isNotice || IslandKinds.isAlwaysOn(activity.kind) { return false }
        if config.disabledKinds.contains(activity.kind) { return true }                       // rule 11
        if rank.islandClass == .urgent { return false }                                     // urgent always shows
        if config.quietInFocus, config.focusActive, rank.isQuietInFocus { return true }        // rule 9
        if rank.islandClass == .transient, config.isSurfaceVisible(activity) { return true }   // rule 8
        return false
    }

    /// Rule 7, coalescing, then show or queue.
    private mutating func arriveTransient(_ record: Transient, now: Date) {
        if var current = showing, current.id == record.id {
            current.activity = record.activity
            current.lastPosted = now
            current.duration = record.duration
            current.expires = now.addingTimeInterval(record.duration)
            showing = current
            return
        }
        if let index = queue.firstIndex(where: { $0.id == record.id }) {
            queue[index].activity = record.activity
            queue[index].lastPosted = now
            queue[index].agingFrom = nil
            queue[index].duration = record.duration
            return
        }
        enqueue(record)
    }

    /// Adds to the queue; overflow drops the highest rank number first, then the oldest (rule 6).
    private mutating func enqueue(_ record: Transient) {
        var waiting = record
        waiting.shownAt = nil
        waiting.expires = nil
        queue.append(waiting)
        while queue.count > IslandConstants.queueCapacity {
            guard let victim = queue.indices.max(by: { a, b in
                let x = queue[a], y = queue[b]
                if x.rank.rank != y.rank.rank { return x.rank.rank < y.rank.rank }
                return x.lastPosted > y.lastPosted   // older counts as "larger" so it is dropped first
            }) else { break }
            queue.remove(at: victim)
        }
    }

    private func sortedQueue() -> [Transient] {
        queue.sorted { $0.rank.rank != $1.rank.rank ? $0.rank.rank < $1.rank.rank : $0.lastPosted > $1.lastPosted }
    }

    private func bestQueued() -> Transient? { sortedQueue().first }

    /// Rank, then recency (rule 2).
    private func outranks(_ a: Transient, _ b: Transient) -> Bool {
        a.rank.rank < b.rank.rank
    }

    private mutating func removeEverywhere(_ id: String) {
        ongoing.removeValue(forKey: id)
        urgents.removeValue(forKey: id)
        if showing?.id == id { showing = nil }
        queue.removeAll { $0.id == id }
    }

    /// Applies expiry, aging, dwell and promotion until stable.
    private mutating func evaluate(now: Date) {
        urgents = urgents.filter { $0.value.expires.map { $0 > now } ?? true }
        // A notice waiting behind an urgent item is not lost to aging: its 5 s run from when the
        // urgent item lets the queue go (also the evaluation in which it goes).
        let wasHeld = heldByUrgent
        heldByUrgent = !urgents.isEmpty
        if wasHeld || heldByUrgent {
            for index in queue.indices where queue[index].rank.isNotice { queue[index].agingFrom = now }
        }
        queue.removeAll { now.timeIntervalSince($0.ageStart) >= IslandConstants.queueMaxAge }   // rule 6 aging
        if let current = showing, let expires = current.expires, expires <= now {
            showing = nil
        }
        guard urgents.isEmpty else { return }
        if let current = showing {
            // Rule 5: a higher-ranked transient replaces this one after the minimum dwell.
            guard let best = bestQueued(), outranks(best, current), let shownAt = current.shownAt,
                  now.timeIntervalSince(shownAt) >= IslandConstants.minimumDwell else { return }
            showing = nil
            queue.removeAll { $0.id == best.id }
            enqueue(current)
            show(best, now: now)
        } else if let best = bestQueued() {
            queue.removeAll { $0.id == best.id }
            show(best, now: now)
        }
    }

    private mutating func show(_ record: Transient, now: Date) {
        var shown = record
        shown.shownAt = now
        shown.expires = now.addingTimeInterval(record.duration)
        showing = shown
    }
}
