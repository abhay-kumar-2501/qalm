import Foundation
import AvionicsCore

/// Filters and orders history for the panel: pinned first, then by fuzzy score (or recency
/// when the query is empty). Matches the 200-character preview and the source app name.
enum ClipboardSearch {
    static func rank(_ items: [ClipboardItem], query: String) -> [ClipboardItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var scored: [(item: ClipboardItem, score: Double, order: Int)] = []
        for (order, item) in items.enumerated() {
            if trimmed.isEmpty {
                scored.append((item, 0, order))
                continue
            }
            var best: Double?
            if let s = FuzzyMatcher.score(query: trimmed, candidate: item.preview)?.score { best = s }
            if let name = item.sourceName, let s = FuzzyMatcher.score(query: trimmed, candidate: name)?.score {
                best = max(best ?? 0, s * 0.8)
            }
            if let detail = item.detail, let s = FuzzyMatcher.score(query: trimmed, candidate: detail)?.score {
                best = max(best ?? 0, s * 0.6)
            }
            if let best { scored.append((item, best, order)) }
        }
        scored.sort { a, b in
            if a.item.isPinned != b.item.isPinned { return a.item.isPinned }
            if a.score != b.score { return a.score > b.score }
            return a.order < b.order
        }
        return scored.map(\.item)
    }
}
