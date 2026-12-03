import Foundation
import QalmCore

/// Filters and orders history for the panel: pinned first, then by fuzzy score (or recency
/// when the query is empty). Matches the 200-character preview, the source app name and the
/// detail fuzzily, and the first 4 KB of long text items by plain word search (every word must
/// appear; a fuzzy subsequence over 4 KB would match almost anything). Before the fuzzy pass two prefilters run (design spec 6.2): the type chip, and the
/// operators typed in the field (`from:safari`, `type:image`, `pinned`).
enum ClipboardSearch {
    /// A query split into operators and the words left for the fuzzy pass.
    struct ParsedQuery: Equatable, Sendable {
        var text: String = ""
        /// `from:` values, lowercased; an item matches when its source name or bundle ID
        /// contains any of them.
        var sources: [String] = []
        /// `type:` flavours; nil when no `type:` was typed.
        var flavors: Set<ClipboardFlavor>?
        var pinnedOnly = false

        var hasFilters: Bool { !sources.isEmpty || flavors != nil || pinnedOnly }
    }

    static func parse(_ query: String) -> ParsedQuery {
        var parsed = ParsedQuery()
        var words: [Substring] = []
        for token in query.split(whereSeparator: \.isWhitespace) {
            let lower = token.lowercased()
            if lower.hasPrefix("from:"), lower.count > 5 {
                parsed.sources.append(String(lower.dropFirst(5)))
            } else if lower.hasPrefix("type:"), let flavors = ClipboardFlavor.parse(typeWord: String(lower.dropFirst(5))) {
                parsed.flavors = (parsed.flavors ?? []).union(flavors)
            } else if lower == "pinned" || lower == "is:pinned" {
                parsed.pinnedOnly = true
            } else {
                words.append(token)
            }
        }
        parsed.text = words.joined(separator: " ")
        return parsed
    }

    /// True when `item` passes the chip and the operators.
    static func passesFilters(_ item: ClipboardItem, chip: ClipboardChip, parsed: ParsedQuery) -> Bool {
        let flavor = item.resolvedFlavor
        if let allowed = chip.flavors, !allowed.contains(flavor) { return false }
        if let allowed = parsed.flavors, !allowed.contains(flavor) { return false }
        if parsed.pinnedOnly && !item.isPinned { return false }
        if !parsed.sources.isEmpty {
            let name = item.sourceName?.lowercased() ?? ""
            let bundle = item.sourceBundleID?.lowercased() ?? ""
            guard parsed.sources.contains(where: { name.contains($0) || bundle.contains($0) }) else { return false }
        }
        return true
    }

    /// Score of an item found only in the text past its preview: below a good preview match.
    static let fullTextScore = 0.5

    /// `fullText` returns the lowercased search prefix of a long text item (`ClipboardStore.searchPrefix`).
    static func rank(_ items: [ClipboardItem], query: String, chip: ClipboardChip = .all,
                     fullText: (UUID) -> ContiguousArray<UInt8>? = { _ in nil }) -> [ClipboardItem] {
        let parsed = parse(query)
        let trimmed = parsed.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let needle = Needle(trimmed)
        let words = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map { ContiguousArray($0.utf8) }
        // Sorts small records (index, pinned, score), not the items themselves.
        var scored: [(order: Int, pinned: Bool, score: Double)] = []
        scored.reserveCapacity(items.count)
        for order in items.indices {
            let item = items[order]
            guard passesFilters(item, chip: chip, parsed: parsed) else { continue }
            if trimmed.isEmpty {
                scored.append((order, item.isPinned, 0))
                continue
            }
            var best: Double?
            if let s = needle.score(trimmed, item.preview) { best = s }
            if let name = item.sourceName, let s = needle.score(trimmed, name) { best = max(best ?? 0, s * 0.8) }
            if let detail = item.detail, let s = needle.score(trimmed, detail) { best = max(best ?? 0, s * 0.6) }
            if best == nil, let text = fullText(item.id), containsAll(words, in: text) { best = fullTextScore }
            if let best { scored.append((order, item.isPinned, best)) }
        }
        scored.sort { a, b in
            if a.pinned != b.pinned { return a.pinned }
            if a.score != b.score { return a.score > b.score }
            return a.order < b.order
        }
        return scored.map { items[$0.order] }
    }

    /// True when every word occurs in `text` (byte search, both already lowercased).
    static func containsAll(_ words: [ContiguousArray<UInt8>], in text: ContiguousArray<UInt8>) -> Bool {
        guard !words.isEmpty else { return false }
        return text.withUnsafeBufferPointer { haystack in
            words.allSatisfy { word in
                word.withUnsafeBufferPointer { w in
                    memmem(haystack.baseAddress, haystack.count, w.baseAddress, w.count) != nil
                }
            }
        }
    }

    /// The query prepared once per pass. Two fast paths keep a 600-item search within 8 ms
    /// (design spec 8): a subsequence reject on lowercased ASCII bytes before any DP, and, for
    /// an ASCII query and candidate, a byte scorer that computes exactly `FuzzyMatcher.score`
    /// (same bands and formula; `FuzzyMatcher` folds every character through Foundation, which
    /// dominates its cost). Anything non-ASCII goes to `FuzzyMatcher` itself.
    final class Needle {
        private let bytes: [UInt8]
        private let asciiOnly: Bool
        private var capacity = 0
        private var prevPos = UnsafeMutablePointer<Int>.allocate(capacity: 1)
        private var prevVal = UnsafeMutablePointer<Double>.allocate(capacity: 1)
        private var curPos = UnsafeMutablePointer<Int>.allocate(capacity: 1)
        private var curVal = UnsafeMutablePointer<Double>.allocate(capacity: 1)
        /// The candidate lowercased, filled once per candidate.
        private var low = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)

        init(_ query: String) {
            let utf8 = query.utf8.filter { $0 != 0x20 && $0 != 0x09 }
            asciiOnly = utf8.allSatisfy { $0 < 0x80 }
            bytes = utf8.map(Self.lower)
            capacity = 1
        }

        deinit {
            prevPos.deallocate()
            prevVal.deallocate()
            curPos.deallocate()
            curVal.deallocate()
            low.deallocate()
        }

        static func lower(_ b: UInt8) -> UInt8 { (b >= 0x41 && b <= 0x5A) ? b + 32 : b }

        /// False only when the candidate certainly cannot match (ASCII subsequence reject).
        func mayMatch(_ candidate: String) -> Bool {
            guard asciiOnly, !bytes.isEmpty else { return true }
            var i = 0
            for b in candidate.utf8 {
                if b >= 0x80 { return true }
                if Self.lower(b) == bytes[i] {
                    i += 1
                    if i == bytes.count { return true }
                }
            }
            return false
        }

        /// Score of `candidate` for `query` (the string this needle was made from), or nil.
        func score(_ query: String, _ candidate: String) -> Double? {
            guard asciiOnly, !bytes.isEmpty else {
                return mayMatch(candidate) ? FuzzyMatcher.score(query: query, candidate: candidate)?.score : nil
            }
            var candidate = candidate
            let result: Double?? = candidate.withUTF8 { buffer -> Double?? in
                // One pass: lowercase into `low`, bail out on non-ASCII, subsequence check.
                reserve(buffer.count)
                let q = bytes
                var qi = 0
                for j in 0..<buffer.count {
                    let b = buffer[j]
                    if b >= 0x80 { return .none }
                    let l = (b >= 0x41 && b <= 0x5A) ? b + 32 : b
                    low[j] = l
                    if qi < q.count, l == q[qi] { qi += 1 }
                }
                guard qi == q.count else { return .some(nil) }
                return .some(asciiScore(buffer))
            }
            switch result {
            case .some(let score): return score
            case .none: return FuzzyMatcher.score(query: query, candidate: candidate)?.score
            }
        }

        private static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || (b >= 0x09 && b <= 0x0D) }
        private static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
        /// `- _ . / \ : ( ) [ ]`, the word separators of `FuzzyMatcher`.
        private static func isSeparator(_ b: UInt8) -> Bool {
            switch b {
            case 0x2D, 0x5F, 0x2E, 0x2F, 0x5C, 0x3A, 0x28, 0x29, 0x5B, 0x5D: true
            default: false
            }
        }

        private func reserve(_ count: Int) {
            guard count > capacity else { return }
            for pointer in [prevPos, curPos] { pointer.deallocate() }
            for pointer in [prevVal, curVal] { pointer.deallocate() }
            low.deallocate()
            capacity = max(count, capacity * 2)
            low = .allocate(capacity: capacity)
            prevPos = .allocate(capacity: capacity)
            curPos = .allocate(capacity: capacity)
            prevVal = .allocate(capacity: capacity)
            curVal = .allocate(capacity: capacity)
        }

        /// `FuzzyMatcher.score` on bytes. The DP keeps only finite cells (a cell is finite only
        /// where the characters are equal), row by row, which gives the same maximum as the
        /// full table.
        private func asciiScore(_ raw: UnsafeBufferPointer<UInt8>) -> Double? {
            let q = bytes
            let n = q.count, m = raw.count
            guard n <= m else { return nil }
            var prefix = true
            let low = self.low
            for i in 0..<n where low[i] != q[i] {
                prefix = false
                break
            }
            if prefix { return n == m ? 1.0 : 0.9 + 0.0999 * (Double(n) / Double(m)) }

            func base(_ j: Int) -> Double {
                var start = j == 0
                if !start {
                    let prev = raw[j - 1], cur = raw[j]
                    start = Self.isSpace(prev) || Self.isSeparator(prev)
                        || (prev >= 0x61 && prev <= 0x7A && cur >= 0x41 && cur <= 0x5A)
                        || (!Self.isDigit(prev) && Self.isDigit(cur))
                }
                return 1.0 + (start ? 2.0 : 0.0)
            }

            let negInf = -Double.infinity
            var prevCount = 0
            let first = q[0]
            for j in 0..<m where low[j] == first {
                prevPos[prevCount] = j
                prevVal[prevCount] = base(j) + (j == 0 ? 1.0 : 0.0)
                prevCount += 1
            }
            guard prevCount > 0 else { return nil }
            var i = 1
            while i < n {
                let qi = q[i]
                var curCount = 0, k = 0
                var running = negInf
                var j = prevPos[0] + 1
                while j < m {
                    if low[j] == qi {
                        while k < prevCount, prevPos[k] <= j - 2 {
                            if prevVal[k] > running { running = prevVal[k] }
                            k += 1
                        }
                        let b = base(j)
                        let consecutive = (k < prevCount && prevPos[k] == j - 1) ? prevVal[k] + b + 3.0 : negInf
                        let gapped = running > negInf ? running + b : negInf
                        let value = max(consecutive, gapped)
                        if value > negInf {
                            curPos[curCount] = j
                            curVal[curCount] = value
                            curCount += 1
                        }
                    }
                    j += 1
                }
                guard curCount > 0 else { return nil }
                swap(&prevPos, &curPos)
                swap(&prevVal, &curVal)
                prevCount = curCount
                i += 1
            }
            var best = negInf
            for index in 0..<prevCount where prevVal[index] > best { best = prevVal[index] }
            let maxRaw = 4.0 + Double(n - 1) * 6.0
            let quality = min(best / maxRaw, 1.0)
            let coverage = Double(n) / Double(m)
            return 0.89 * (0.75 * quality + 0.25 * coverage)
        }
    }
}
