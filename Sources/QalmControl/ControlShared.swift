import Foundation
import QalmCore

/// Scoring convention of spec 3.5 for commands (the launcher's `Ranking.commandScore`, which is
/// internal to QalmLauncher): `0.5 + 0.4 x fuzzy`, nothing for an empty query.
enum ControlRanking {
    static func commandScore(query: String, title: String) -> Double? {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return FuzzyMatcher.score(query: text, candidate: title).map { 0.5 + 0.4 * $0.score }
    }

    /// Best score over several candidates (title and keywords).
    static func bestScore(query: String, candidates: [String]) -> Double? {
        candidates.compactMap { commandScore(query: query, title: $0) }.max()
    }

    /// Score of a row produced by a typed command with arguments (`awake 1h`, `volume 40`):
    /// the exact-word band, so it sits above fuzzy matches.
    static let argumentScore = 0.9
}

/// The query split into a lowercased first word and the rest (`"awake 1h30m"` -> `("awake", "1h30m")`).
func splitCommand(_ text: String) -> (word: String, rest: String) {
    let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
    guard let space = trimmed.firstIndex(of: " ") else { return (trimmed, "") }
    return (String(trimmed[..<space]), trimmed[space...].trimmingCharacters(in: .whitespaces))
}

/// One snapshot, then done. An empty snapshot finishes without yielding, which clears the rows.
@MainActor func singleSnapshot(_ items: [CommandItem]) -> AsyncStream<[CommandItem]> {
    AsyncStream { continuation in
        if !items.isEmpty { continuation.yield(items) }
        continuation.finish()
    }
}

/// One-shot scheduler with a bounded leeway: 10% of the delay, at most 30 s (Core's
/// `RunLoopScheduler` allows 10% without a cap, which is minutes late for a long keep-awake).
@MainActor final class LeewayScheduler: OneShotScheduling {
    init() {}

    func schedule(after seconds: Double, _ body: @escaping @MainActor () -> Void) -> ObservationToken {
        let timer = Timer(timeInterval: max(0, seconds), repeats: false) { _ in
            MainActor.assumeIsolated { body() }
        }
        timer.tolerance = min(max(0.05, seconds * 0.1), 30)
        RunLoop.main.add(timer, forMode: .common)
        nonisolated(unsafe) let unsafeTimer = timer
        return ObservationToken {
            if Thread.isMainThread {
                unsafeTimer.invalidate()
            } else {
                DispatchQueue.main.async { unsafeTimer.invalidate() }
            }
        }
    }
}
