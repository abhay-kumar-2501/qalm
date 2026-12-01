import Foundation

/// Software dimming (spec 10.11): gate and pure maths.
enum DimmingFeature {
    /// Open point 19: the window server restores the gamma table when the process dies. Checked
    /// on macOS 26.5 (MacBook Air M4, built-in display) on 2026-12-01 with a throwaway harness:
    /// a child set f = 0.9 with `CGSetDisplayTransferByFormula`, the parent saw the dimmed table,
    /// the child was killed with SIGKILL, and 1 s later the table equalled the baseline exactly
    /// (max difference 0.0); `CGDisplayRestoreColorSyncSettings` after a set also restored it
    /// exactly. With this false the dim commands, verb and hotkey action are absent.
    static let isVerified = true

    /// Lowest gamma factor: the screen can never go black.
    static let floor = 0.15
    /// `dim up` / `dim down` step, in percent.
    static let step = 10
    /// Level used by the hotkey when nothing was dimmed before.
    static let defaultLevel = 50

    /// Clamps a dim percentage to 0...100.
    static func clamp(_ percent: Int) -> Int { min(max(percent, 0), 100) }

    /// Gamma factor for a dim percentage: 0 -> 1.0 (no change), 100 -> `floor`, linear between.
    static func factor(percent: Int) -> Double {
        let p = Double(clamp(percent)) / 100
        // Written from the floor up so both ends are exact (100 -> floor, 0 -> 1.0).
        return floor + (1.0 - p) * (1.0 - floor)
    }

    /// The next level after `dim down` (darker) or `dim up` (brighter).
    static func stepped(_ current: Int, darker: Bool) -> Int {
        clamp(current + (darker ? step : -step))
    }

    /// `dim 60`, `dim 60%`, `dim down`, `dim up`, `dim off`, each with an optional display word
    /// after it (`dim 40 external`). Returns the action and the display text, nil when unparsable.
    static func parse(arguments: String) -> (action: DimAction, display: String?)? {
        var words = arguments.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return (.prompt, nil) }
        words.removeFirst()
        let display = words.isEmpty ? nil : words.joined(separator: " ")
        switch first {
        case "off", "0", "0%": return (.off, display)
        case "down", "more", "-", "darker": return (.darker, display)
        case "up", "less", "+", "brighter": return (.brighter, display)
        default:
            let digits = first.hasSuffix("%") ? String(first.dropLast()) : first
            guard let value = Int(digits), (0...100).contains(value) else { return nil }
            return (value == 0 ? .off : .set(value), display)
        }
    }
}

enum DimAction: Equatable, Sendable {
    case prompt
    case set(Int)
    case darker
    case brighter
    case off
}
