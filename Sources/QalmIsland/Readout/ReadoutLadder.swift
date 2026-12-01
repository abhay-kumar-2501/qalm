import CoreGraphics
import Foundation
import QalmCore

/// Whether macOS hid the readout's status item (spec 8.2). Pure; the controller reads the three
/// inputs from the item's button window.
///
/// Day-1 finding on macOS 26.5 (open point 2): a status item that fits has `occlusionState`
/// containing `.visible` and a frame right of the notch; one that does not fit has an
/// `occlusionState` without `.visible` and a frame far left (minX -715). Both signals work, so
/// both are kept. The item's window number does not fit `CGWindowID`, so `CGWindowList` is not used.
enum ReadoutVisibility {
    static func isHidden(windowExists: Bool, occlusionVisible: Bool, frame: CGRect, notch: NotchInfo?) -> Bool {
        guard windowExists, occlusionVisible else { return true }
        if let notch, frame.minX < notch.rect.maxX { return true }
        return false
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
    var level: Level { levels[index] }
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
        if hidden {
            holdStart = now
            guard !isAtBottom else { return false }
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

    /// The field list changed: start again from `full`.
    mutating func reset(fieldCount: Int) {
        self.fieldCount = max(0, fieldCount)
        index = 0
        holdStart = nil
    }
}
