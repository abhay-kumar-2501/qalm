import Foundation

// Activity contracts, spec section 3.4. Features post; the Island (B) listens. Frozen.

public enum ActivityKind: String, Sendable, CaseIterable {
    case power, audio, brightness, privacy, nowPlaying, timer, claude, autopilot, automation, clipboard, windowSnap,
         bluetooth, calendar, focus, keepAwake, network, notice
    /// Create & capture (`QalmCapture`): text from screen and the like. Added after 3.4 froze.
    case capture
}

public enum ActivityLifetime: Sendable, Equatable {
    case transient(seconds: Double)
    case ongoing                                     // until end(id:) is called
}

public enum ActivityUrgency: Sendable { case normal, urgent }   // urgent: timer finished, battery critical

public struct ActivityGlyph: Sendable, Equatable {
    public var symbol: String                        // SF Symbol
    public var tint: HUDTint                         // .primary, .accent, .caution, .muted, .normal, .warning
    public var progress: Double?                     // 0...1 draws a ring round the glyph

    public init(symbol: String, tint: HUDTint = .accent, progress: Double? = nil) {
        self.symbol = symbol
        self.tint = tint
        self.progress = progress
    }
}

public enum ActivityReadout: Sendable, Equatable {
    case none
    case text(String)                                // at most 8 monospaced characters, unit included
    case level(Double)                               // 0...1 segmented bar (volume, brightness)
    case countdown(until: Date)                      // rendered with Text(timerInterval:), no app timer
    case stopwatch(since: Date)
}

public struct ActivityAction: Sendable, Identifiable {
    public let id: String; public let title: String; public let symbol: String
    public let run: @MainActor @Sendable () -> Void

    public init(id: String, title: String, symbol: String, run: @escaping @MainActor @Sendable () -> Void) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.run = run
    }
}

public struct Activity: Sendable, Identifiable {
    public let id: String                            // also the coalescing key: "audio.volume"
    public var kind: ActivityKind
    public var lifetime: ActivityLifetime
    public var urgency: ActivityUrgency
    public var glyph: ActivityGlyph
    public var readout: ActivityReadout
    public var title: String                         // expanded view
    public var subtitle: String?
    public var rows: [(label: String, value: String)]
    public var actions: [ActivityAction]             // at most 3

    /// Actions beyond the third are dropped (the tray has room for three).
    public init(id: String, kind: ActivityKind, lifetime: ActivityLifetime, urgency: ActivityUrgency = .normal,
                glyph: ActivityGlyph, readout: ActivityReadout = .none, title: String, subtitle: String? = nil,
                rows: [(label: String, value: String)] = [], actions: [ActivityAction] = []) {
        self.id = id
        self.kind = kind
        self.lifetime = lifetime
        self.urgency = urgency
        self.glyph = glyph
        self.readout = readout
        self.title = title
        self.subtitle = subtitle
        self.rows = rows
        self.actions = Array(actions.prefix(Self.maxActions))
    }

    public static let maxActions = 3
    /// Longest `.text` readout, unit included.
    public static let maxReadoutCharacters = 8
}

@MainActor public protocol ActivityPosting: AnyObject {
    func post(_ activity: Activity)                  // same id replaces in place and restarts a transient's clock
    func end(id: String)
    var current: [Activity] { get }
    func observe(_ onChange: @escaping @MainActor (ActivityEvent) -> Void) -> ObservationToken

    /// No echo (6.4 rule 8): a feature says its own surface for `kind` (Claude's chat panel, the
    /// clipboard history, the Autopilot task panel) is on screen or gone. `surface` names it, so
    /// a feature with two surfaces of one kind reports each; the kind counts as visible while
    /// any of its surfaces is. Observers get `.surfaceChanged` when a kind's visibility flips.
    /// Default: does nothing.
    func setSurface(_ surface: String, of kind: ActivityKind, visible: Bool)
    /// Kinds with a surface on screen now. Default: none.
    var visibleSurfaces: Set<ActivityKind> { get }
}

public extension ActivityPosting {
    func setSurface(_ surface: String, of kind: ActivityKind, visible: Bool) {}
    var visibleSurfaces: Set<ActivityKind> { [] }
}

public enum ActivityEvent: Sendable {
    case posted(Activity)
    /// `end(id:)` was called: the owner took the activity away.
    case ended(id: String)
    /// A transient's time ran out on the bus's own clock (nobody called `end(id:)`). The Island
    /// times transients itself, so it may ignore this for ones it is still showing or queueing.
    case expired(id: String)
    /// A feature's own surface for `kind` appeared or went (`setSurface(_:of:visible:)`): while
    /// it is visible the Island does not echo that kind's activities.
    case surfaceChanged(ActivityKind, visible: Bool)
}
