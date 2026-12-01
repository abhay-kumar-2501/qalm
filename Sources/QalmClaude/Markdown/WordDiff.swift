import Foundation

/// Word-level diff used for the "what changed" view of an edit.
enum WordDiff {
    enum Op: Equatable, Sendable {
        case same(String)
        case inserted(String)
        case deleted(String)
    }

    /// Either side with more tokens than this gets no diff.
    static let maxTokens = 2_000

    /// Word-level diff of `old` -> `new`: LCS over whitespace-split tokens. Consecutive tokens of the
    /// same kind are merged into one op joined by single spaces. nil when either side has more than
    /// `maxTokens` tokens. In a replacement the deleted op comes before the inserted op.
    static func diff(_ old: String, _ new: String) -> [Op]? {
        let a = old.split(whereSeparator: { $0.isWhitespace })
        let b = new.split(whereSeparator: { $0.isWhitespace })
        if a.count > maxTokens || b.count > maxTokens { return nil }

        // Intern tokens as ints so the inner loop compares integers.
        var ids: [Substring: Int] = [:]
        func id(_ s: Substring) -> Int {
            if let v = ids[s] { return v }
            let v = ids.count
            ids[s] = v
            return v
        }
        let ai = a.map(id)
        let bi = b.map(id)

        var prefix = 0
        while prefix < ai.count, prefix < bi.count, ai[prefix] == bi[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < ai.count - prefix, suffix < bi.count - prefix,
              ai[ai.count - 1 - suffix] == bi[bi.count - 1 - suffix] { suffix += 1 }

        var raw: [(kind: Int, word: Substring)] = []  // 0 same, 1 deleted, 2 inserted
        for k in 0..<prefix { raw.append((0, a[k])) }

        let aMid = Array(ai[prefix..<(ai.count - suffix)])
        let bMid = Array(bi[prefix..<(bi.count - suffix)])
        let n = aMid.count
        let m = bMid.count
        let aBase = prefix
        let bBase = prefix

        if n == 0 {
            for k in 0..<m { raw.append((2, b[bBase + k])) }
        } else if m == 0 {
            for k in 0..<n { raw.append((1, a[aBase + k])) }
        } else {
            // lcs[i][j] = LCS length of aMid[i...] and bMid[j...], flat and 16 bit (max 2000).
            let w = m + 1
            var lcs = [UInt16](repeating: 0, count: (n + 1) * w)
            var i = n - 1
            while i >= 0 {
                var j = m - 1
                while j >= 0 {
                    lcs[i * w + j] = aMid[i] == bMid[j]
                        ? lcs[(i + 1) * w + j + 1] + 1
                        : max(lcs[(i + 1) * w + j], lcs[i * w + j + 1])
                    j -= 1
                }
                i -= 1
            }
            var x = 0
            var y = 0
            while x < n, y < m {
                if aMid[x] == bMid[y] {
                    raw.append((0, a[aBase + x]))
                    x += 1
                    y += 1
                } else if lcs[(x + 1) * w + y] >= lcs[x * w + y + 1] {
                    raw.append((1, a[aBase + x]))
                    x += 1
                } else {
                    raw.append((2, b[bBase + y]))
                    y += 1
                }
            }
            while x < n { raw.append((1, a[aBase + x])); x += 1 }
            while y < m { raw.append((2, b[bBase + y])); y += 1 }
        }

        for k in 0..<suffix { raw.append((0, a[a.count - suffix + k])) }

        // Merge runs of the same kind.
        var ops: [Op] = []
        var runKind = -1
        var words: [Substring] = []
        func flush() {
            guard runKind >= 0 else { return }
            let text = words.joined(separator: " ")
            switch runKind {
            case 0: ops.append(.same(text))
            case 1: ops.append(.deleted(text))
            default: ops.append(.inserted(text))
            }
            words.removeAll(keepingCapacity: true)
        }
        for item in raw {
            if item.kind != runKind {
                flush()
                runKind = item.kind
            }
            words.append(item.word)
        }
        flush()
        return ops
    }
}
