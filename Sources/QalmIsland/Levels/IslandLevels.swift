import Foundation
import QalmCore

/// The small mark after a level readout's icon in the left wing: which way the key pressed
/// moved the level ("+" / "−"), or that the level is at its top. It sits in a fixed slot, so the
/// wings never change width when it comes and goes (the left wing is already as wide as the
/// value's), and they stay mirror-symmetric about the notch.
enum IslandLevelMark: String, Sendable, Equatable {
    case up, down, max
}

/// Pure rules for the Island's volume and brightness readouts (acceptance D2, G6, H6): which mark
/// a key press shows, which icon, what a device with no volume control says. No UI, no timers.
enum IslandLevels {
    /// The row a level activity carries its mark in; the face reads it, the card never shows it.
    static let markRowLabel = "Press"
    /// How long the "+" / "−" stays after the last press (the level and its icon stay for the
    /// readout's own lifetime).
    static let markSeconds: Double = 0.8
    /// A level at or above this is "max" (a 1 % step of a device's own curve is never rounded to it).
    static let maxLevel: Double = 0.995
    /// A move smaller than this is not a direction (float noise from the audio device).
    static let epsilon: Double = 0.0005
    /// The wing text for an output with no volume control (HDMI, some AirPlay): never a number.
    /// Eight characters at most (`Activity.maxReadoutCharacters`).
    static let noVolumeText = "Fixed"
    static let noVolumeMessage = "This device controls its own volume."

    static func isMax(_ level: Double) -> Bool { level >= maxLevel }

    /// The mark for a press that moved a level from `old` to `new` (both 0...1, mute not applied).
    static func mark(from old: Double?, to new: Double) -> IslandLevelMark? {
        if isMax(new) { return .max }
        guard let old else { return nil }
        if new > old + epsilon { return .up }
        if new < old - epsilon { return .down }
        return nil
    }

    /// What stays once the direction has faded: only "max" outlasts it.
    static func resting(level: Double) -> IslandLevelMark? { isMax(level) ? .max : nil }

    /// Speaker icon: slashed when muted or at 0, waves by level.
    static func volumeSymbol(level: Double, muted: Bool) -> String {
        if muted || level <= 0 { return "speaker.slash.fill" }
        return level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    /// `activity` with its mark row set to `mark` (or removed), living `seconds` more.
    static func marked(_ activity: Activity, _ mark: IslandLevelMark?, seconds: Double? = nil) -> Activity {
        var out = activity
        out.rows.removeAll { $0.label == markRowLabel }
        if let mark { out.rows.append((markRowLabel, mark.rawValue)) }
        if let seconds { out.lifetime = .transient(seconds: seconds) }
        return out
    }
}

/// Tracks one level's last value and fades its direction mark after `IslandLevels.markSeconds`.
/// Key repeat re-arms the single one-shot: nothing stacks, and an idle readout holds no timer.
@MainActor final class IslandLevelMarks {
    private let scheduler: (any OneShotScheduling)?
    private var level: Double?
    private var token: ObservationToken?

    init(scheduler: (any OneShotScheduling)?) { self.scheduler = scheduler }

    /// The level now shown is the current state, not a press.
    func seed(_ level: Double?) { self.level = level }

    /// Seeds only when nothing is known yet (the first press after install).
    func seedIfEmpty(_ level: Double?) { if self.level == nil { self.level = level } }

    /// A level moved to `new`: its mark now, and `settle` called with the resting mark once the
    /// direction has faded.
    func press(to new: Double, settle: @escaping @MainActor (IslandLevelMark?) -> Void) -> IslandLevelMark? {
        let mark = IslandLevels.mark(from: level, to: new)
        level = new
        token = nil
        if let mark, mark != IslandLevels.resting(level: new) {
            token = scheduler?.schedule(after: IslandLevels.markSeconds) { [weak self] in
                self?.token = nil
                settle(IslandLevels.resting(level: new))
            }
        }
        return mark
    }

    func cancel() { token = nil }
}

extension IslandFace {
    /// What VoiceOver reads for the closed Island: the title and, for a level or a short text
    /// value, the value ("Volume, 62 percent", "Volume, Muted", "LG HDR 4K, Fixed"). Counts and
    /// timers are left to their own labels.
    var spokenSummary: String {
        guard case .text(let text) = value, !text.isEmpty else { return title }
        let spoken = text.replacingOccurrences(of: "%", with: " percent").replacingOccurrences(of: "≈", with: "about")
        let direction: String = switch levelMark {
        case .up?: ", rising"
        case .down?: ", falling"
        case .max?: ", maximum"
        case nil: ""
        }
        return text == title ? title : "\(title), \(spoken)\(direction)"
    }
}
