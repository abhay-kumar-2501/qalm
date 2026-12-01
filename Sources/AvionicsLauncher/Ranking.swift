import Foundation
import AvionicsCore

/// Scoring convention of section 3.5 so providers interleave sensibly.
enum Ranking {
    static func appScore(query: String, name: String) -> Double? {
        FuzzyMatcher.score(query: query, candidate: name).map { 0.6 + 0.4 * $0.score }
    }

    /// System actions and live queries.
    static func commandScore(query: String, title: String) -> Double? {
        FuzzyMatcher.score(query: query, candidate: title).map { 0.5 + 0.4 * $0.score }
    }

    static func fileScore(query: String, name: String) -> Double? {
        FuzzyMatcher.score(query: query, candidate: name).map { 0.3 + 0.4 * $0.score }
    }

    static let exactScore = 1.0

    /// Highest score first; shorter names, then alphabetical, break ties so "Safari" beats
    /// "Safari Technology Preview" for `saf`.
    static func rankApps(query: String, apps: [AppEntry], limit: Int) -> [(app: AppEntry, score: Double)] {
        var scored: [(app: AppEntry, score: Double)] = []
        for app in apps {
            guard let score = appScore(query: query, name: app.name) else { continue }
            scored.append((app, score))
        }
        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.app.name.count != b.app.name.count { return a.app.name.count < b.app.name.count }
            return a.app.path < b.app.path
        }
        return Array(scored.prefix(limit))
    }

    /// Re-ranks Spotlight hits with `FuzzyMatcher`: drops non-matches and apps, hidden items and
    /// anything in `~/Library`, then sorts by score, newest first on ties.
    static func rankFiles(query: String, hits: [FileHit], home: URL, limit: Int) -> [(hit: FileHit, score: Double)] {
        let library = home.appendingPathComponent("Library").path + "/"
        var scored: [(hit: FileHit, score: Double)] = []
        for hit in hits {
            if hit.contentType == "com.apple.application-bundle" { continue }
            let path = hit.url.path
            if path.hasPrefix(library) { continue }
            if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
            guard let score = fileScore(query: query, name: hit.displayName) else { continue }
            scored.append((hit, score))
        }
        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return (a.hit.modified ?? .distantPast) > (b.hit.modified ?? .distantPast)
        }
        return Array(scored.prefix(limit))
    }
}
