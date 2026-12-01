import Foundation

/// Words and numbers for the Plan & time panel.
enum TimeText {
    /// `1 h 30 min`, `25 min`, `2 h`, `45 s` (under a minute), `0 min`.
    static func length(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total > 0, total < 60 { return "\(total) s" }
        let minutes = Int((Double(total) / 60).rounded())
        let h = minutes / 60, m = minutes % 60
        switch (h, m) {
        case (0, _): return "\(m) min"
        case (_, 0): return "\(h) h"
        default: return "\(h) h \(m) min"
        }
    }

    /// `1 hour 30 minutes`, `25 minutes`, `1 minute`, `40 seconds`, for VoiceOver.
    static func spoken(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total > 0, total < 60 { return total == 1 ? "1 second" : "\(total) seconds" }
        let minutes = Int((Double(total) / 60).rounded())
        let h = minutes / 60, m = minutes % 60
        let hours = h == 1 ? "1 hour" : "\(h) hours"
        let mins = m == 1 ? "1 minute" : "\(m) minutes"
        switch (h, m) {
        case (0, _): return mins
        case (_, 0): return hours
        default: return "\(hours) \(mins)"
        }
    }

    /// A stopwatch reading with hundredths, padded like the system's stopwatch format:
    /// `00:07.25`, `12:03.40`, `1:02:03.45`. Truncates, so it never shows a hundredth that has
    /// not passed.
    static func hundredths(_ seconds: Double) -> String {
        let centis = max(0, Int((seconds * 100).rounded(.down)))
        let cs = centis % 100
        let totalSeconds = centis / 100
        let h = totalSeconds / 3600, m = (totalSeconds % 3600) / 60, s = totalSeconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d.%02d", h, m, s, cs) : String(format: "%02d:%02d.%02d", m, s, cs)
    }
}
