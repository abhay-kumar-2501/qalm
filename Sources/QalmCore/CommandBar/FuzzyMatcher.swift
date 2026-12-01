import Foundation

public enum FuzzyMatcher {
    /// nil when the query is not a subsequence. Score 0...1; prefix and word-start matches rank higher.
    ///
    /// Matching ignores case and diacritics; spaces in the query are ignored. Score bands:
    /// exact match 1.0; prefix 0.9...1.0; anything else below 0.9, higher for word-start and
    /// consecutive matches and for shorter candidates. An empty query matches with score 0.
    public static func score(query: String, candidate: String) -> (score: Double, matched: [Range<String.Index>])? {
        let q = query.filter { !$0.isWhitespace }.map(fold)
        if q.isEmpty { return (0, []) }
        let indices = Array(candidate.indices)
        let chars = Array(candidate)
        let c = chars.map(fold)
        let n = q.count, m = c.count
        guard n <= m else { return nil }

        // Exact and prefix.
        if q == c { return (1.0, [candidate.startIndex..<candidate.endIndex]) }
        if Array(c.prefix(n)) == q {
            let coverage = Double(n) / Double(m)
            return (0.9 + 0.0999 * coverage, [candidate.startIndex..<indices[n - 1].advanced(in: candidate)])
        }

        // Quick subsequence check.
        var qi = 0
        for ch in c where qi < n && ch == q[qi] { qi += 1 }
        guard qi == n else { return nil }

        // DP: best[i][j] = best score with q[i] matched at c[j].
        let wordStart: [Bool] = (0..<m).map { j in
            if j == 0 { return true }
            let prev = chars[j - 1], cur = chars[j]
            if prev.isWhitespace || "-_./\\:()[]".contains(prev) { return true }
            if prev.isLowercase && cur.isUppercase { return true }
            if !prev.isNumber && cur.isNumber { return true }
            return false
        }
        let negInf = -Double.infinity
        var best = Array(repeating: Array(repeating: negInf, count: m), count: n)
        var back = Array(repeating: Array(repeating: -1, count: m), count: n)
        for i in 0..<n {
            var runningBest = negInf, runningArg = -1   // best of row i-1 over columns < j-1
            for j in i..<m {
                if i > 0, j - 2 >= 0, best[i - 1][j - 2] > runningBest {
                    runningBest = best[i - 1][j - 2]; runningArg = j - 2
                }
                guard c[j] == q[i] else { continue }
                var base = 1.0 + (wordStart[j] ? 2.0 : 0.0)
                if i == 0 {
                    if j == 0 { base += 1.0 }        // match at the very start
                    best[i][j] = base
                    continue
                }
                // Consecutive with previous match, or a gap.
                let consecutive = best[i - 1][j - 1] > negInf ? best[i - 1][j - 1] + base + 3.0 : negInf
                let gapped = runningBest > negInf ? runningBest + base : negInf
                if consecutive >= gapped, consecutive > negInf {
                    best[i][j] = consecutive; back[i][j] = j - 1
                } else if gapped > negInf {
                    best[i][j] = gapped; back[i][j] = runningArg
                }
            }
        }
        var endJ = -1
        var raw = negInf
        for j in 0..<m where best[n - 1][j] > raw { raw = best[n - 1][j]; endJ = j }
        guard endJ >= 0 else { return nil }

        var positions = [Int](repeating: 0, count: n)
        var j = endJ
        for i in stride(from: n - 1, through: 0, by: -1) {
            positions[i] = j
            j = back[i][j]
        }

        let maxRaw = 4.0 + Double(n - 1) * 6.0
        let quality = min(raw / maxRaw, 1.0)
        let coverage = Double(n) / Double(m)
        let score = 0.89 * (0.75 * quality + 0.25 * coverage)

        // Merge matched positions into ranges.
        var ranges: [Range<String.Index>] = []
        var start = positions[0], last = positions[0]
        for p in positions.dropFirst() {
            if p == last + 1 { last = p; continue }
            ranges.append(indices[start]..<indices[last].advanced(in: candidate))
            start = p; last = p
        }
        ranges.append(indices[start]..<indices[last].advanced(in: candidate))
        return (score, ranges)
    }

    private static func fold(_ ch: Character) -> String {
        // ASCII needs only lower-casing; Foundation folding per character is the hot spot of
        // highlighting a full result list (spec 8: keystroke → rows ≤ 8 ms).
        if let ascii = ch.asciiValue {
            return String(UnicodeScalar((65...90).contains(ascii) ? ascii + 32 : ascii))
        }
        return String(ch).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

private extension String.Index {
    func advanced(in string: String) -> String.Index { string.index(after: self) }
}
