import CoreGraphics
import Foundation
import QalmCore

/// Whether macOS crowded the readout's status item out (spec 8.2, round 2 A1). Pure; the
/// controller reads the inputs from the item's button window and the shared menu bar signal.
///
/// Day-1 finding on macOS 26.5 (open point 2): a status item that fits has `occlusionState`
/// containing `.visible` and a frame right of the notch; one that does not fit has a frame far left
/// (minX -715) and is occluded. A hidden menu bar (a full-screen Space, an auto-hidden bar) also
/// occludes every status item, but leaves its frame in place: that is not crowding. Only a
/// displaced frame (left of the notch, or off the display) is. The item's window number does not
/// fit `CGWindowID`, so `CGWindowList` is not used for the item itself.
enum ReadoutVisibility {
    enum State: Equatable {
        /// On screen where it belongs.
        case visible
        /// macOS moved it out of the menu bar: it does not fit.
        case crowded
        /// The menu bar is hidden; the item is in place. The ladder holds still.
        case barHidden
    }

    /// A display that has a menu bar, as the readout sees it.
    struct Screen: Equatable {
        var frame: CGRect
        var notch: NotchInfo?
    }

    /// The display whose menu bar holds an item with this frame (B1): its frame's top edge is in
    /// that display's top band (in place, or just above it while an auto-hidden bar is away) and
    /// its middle is within the display's width. Nil: on no menu bar at all.
    static func screen(holding frame: CGRect, among screens: [Screen]) -> Screen? {
        screens.first { screen in
            frame.minY >= screen.frame.maxY - 50 && frame.minY <= screen.frame.maxY + 1
                && screen.frame.minX <= frame.midX && frame.midX <= screen.frame.maxX
        }
    }

    /// The item against the menu bar it is on (B1): `screens` are the displays that have a menu
    /// bar (every display with separate Spaces, else the primary one). On none of them: crowded;
    /// on one: crowded when displaced there (under its notch, past its edge), else visible or, with
    /// that display's bar hidden (`menuBarHidden(frame)`), a hidden bar.
    static func state(windowExists: Bool, occlusionVisible: Bool, frame: CGRect, screens: [Screen],
                      menuBarHidden: (CGRect) -> Bool) -> State {
        guard windowExists, let screen = screen(holding: frame, among: screens) else { return .crowded }
        return state(windowExists: true, occlusionVisible: occlusionVisible, frame: frame, notch: screen.notch,
                     menuBarScreen: screen.frame, menuBarHidden: menuBarHidden(screen.frame))
    }

    /// `menuBarScreen`: the frame of the display whose menu bar the item lives in: an item past
    /// its edges is crowded out. The displaced-frame test runs first, so a bar that hides itself
    /// (auto-hide set to Always) never masks crowding.
    static func state(windowExists: Bool, occlusionVisible: Bool, frame: CGRect, notch: NotchInfo?,
                      menuBarScreen: CGRect? = nil, menuBarHidden: Bool = false) -> State {
        guard windowExists else { return .crowded }
        if let screen = menuBarScreen, frame.minX < screen.minX - 0.5 || frame.maxX > screen.maxX + 0.5 { return .crowded }
        if let notch, frame.minX < notch.rect.maxX { return .crowded }
        if menuBarHidden || !occlusionVisible { return .barHidden }
        return .visible
    }
}

/// The fallback ladder of spec 8.2 as a pure state machine with an injected clock.
///
/// Levels, from best to worst: `full`, `compact` (compact, no glyphs), `dropped(n)` (the last `n`
/// fields dropped, down to one field left), `glyph` (one ring glyph, tooltip = full readout),
/// `island` (stop fighting).
///
/// - "Hidden" observed: step down one level. The controller re-evaluates after each step.
/// - "Visible" observed: once `hold` seconds have passed since the last hidden observation or
///   the last step (whichever is later), step up one level. Every step up restarts the hold, so
///   the ladder cannot oscillate faster than once per `hold`.
/// - Menu bar hidden (round 2 A1, A2): the ladder freezes. Steps taken in the `hold` before the
///   bar hid were the bar hiding, not crowding: freezing restores the level from before them at
///   once, and the level stays put until the bar shows again (no climbing back one step per hold).
struct ReadoutLadder: Equatable {
    enum Level: Equatable {
        case full
        case compact
        case dropped(Int)
        case glyph
        case island
    }

    /// Seconds a visible reading must persist before stepping up.
    static let defaultHold: TimeInterval = 10

    private(set) var fieldCount: Int
    private(set) var index = 0
    /// When the hold started: the last hidden observation or the last level change.
    private(set) var holdStart: Date?
    let hold: TimeInterval
    /// True while the menu bar is hidden: observations are ignored.
    private(set) var isFrozen = false
    /// The level before the latest run of steps down, and when its last step was.
    private var dropStart: Drop?
    private struct Drop: Equatable {
        var index: Int
        var time: Date
    }

    init(fieldCount: Int, hold: TimeInterval = ReadoutLadder.defaultHold) {
        self.fieldCount = max(0, fieldCount)
        self.hold = hold
    }

    /// Every level for `fieldCount` fields, best first.
    static func levels(fieldCount: Int) -> [Level] {
        var result: [Level] = [.full, .compact]
        if fieldCount > 1 { result += (1..<fieldCount).map { Level.dropped($0) } }
        result += [.glyph, .island]
        return result
    }

    var levels: [Level] { Self.levels(fieldCount: fieldCount) }
    /// The level shown: `.island` while pinned there by choice, else the ladder's own.
    var level: Level { isPinnedToIsland ? .island : levels[index] }
    /// True while the user keeps the readout in the Island: the ladder holds its own level
    /// underneath and ignores observations, so unpinning restores that level.
    private(set) var isPinnedToIsland = false
    var isAtBottom: Bool { index == levels.count - 1 }

    /// Fields shown at the current level.
    var visibleFieldCount: Int {
        if case .dropped(let n) = level { return max(1, fieldCount - n) }
        return fieldCount
    }

    /// When the next step up becomes possible (if the item stays visible); nil at `full`.
    var nextStepUp: Date? {
        guard index > 0, let holdStart else { return nil }
        return holdStart.addingTimeInterval(hold)
    }

    /// Feeds one observation. Returns true when the level changed.
    @discardableResult
    mutating func observe(hidden: Bool, now: Date) -> Bool {
        guard !isFrozen, !isPinnedToIsland else { return false }
        if hidden {
            holdStart = now
            guard !isAtBottom else { return false }
            // A run of steps down: the level before its first step, and the time of its last.
            if let drop = dropStart, now.timeIntervalSince(drop.time) <= hold {
                dropStart?.time = now
            } else {
                dropStart = Drop(index: index, time: now)
            }
            index += 1
            return true
        }
        guard index > 0 else { return false }
        guard let start = holdStart else {
            // Visible since before the ladder started counting: start the hold now.
            holdStart = now
            return false
        }
        guard now.timeIntervalSince(start) >= hold else { return false }
        index -= 1
        holdStart = now
        return true
    }

    /// The menu bar was found hidden. Returns true when the level changed (steps down taken in
    /// the last `hold` are undone at once).
    @discardableResult
    mutating func freeze(now: Date) -> Bool {
        guard !isFrozen else { return false }
        isFrozen = true
        holdStart = nil
        guard let drop = dropStart, now.timeIntervalSince(drop.time) <= hold, drop.index < index else {
            dropStart = nil
            return false
        }
        index = drop.index
        dropStart = nil
        return true
    }

    /// The menu bar shows again: the level is the one from before it hid; a step up waits a full
    /// hold from now, as after any change.
    mutating func thaw(now: Date) {
        guard isFrozen else { return }
        isFrozen = false
        holdStart = now
        dropStart = nil
    }

    /// Keeps the readout in the Island by choice (or releases it). The level underneath is kept.
    /// Returns true when the shown level changed. Unpinning starts a fresh hold from `now`.
    @discardableResult
    mutating func pinToIsland(_ pinned: Bool, now: Date) -> Bool {
        guard pinned != isPinnedToIsland else { return false }
        let before = level
        isPinnedToIsland = pinned
        if !pinned { holdStart = now; dropStart = nil }
        return level != before
    }

    /// The field list changed: start again from `full`.
    mutating func reset(fieldCount: Int) {
        self.fieldCount = max(0, fieldCount)
        index = 0
        holdStart = nil
        isFrozen = false
        dropStart = nil
    }
}
