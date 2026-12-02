/// The model-facing line format (UI-tree design §1.5): `ref role "name" =value flags`, one space of
/// indent per level. Every output stops at a token cap, deterministically, depth-first (a parent
/// is never cut from before its children) and ends with a line saying what was cut.
public enum UITreeSerializer {
    public static let blockers: Set<String> = ["window", "sheet", "dialog", "alert"]

    /// About 3.5 bytes per token (2,000 tokens ≈ 7,000 characters, §1.5), rounded up. Counting
    /// UTF-8 bytes overestimates CJK text a little, which errs on the safe side of a cap.
    public static func tokens(_ s: String) -> Int { tokens(bytes: s.utf8.count) }
    static func tokens(bytes: Int) -> Int { (bytes * 2 + 6) / 7 }

    public static func line(_ n: UINode, indent: Int? = nil) -> String {
        var s = String(repeating: " ", count: indent ?? n.depth) + "\(n.ref) \(n.role)"
        if !n.name.isEmpty { s += " \"\(n.name)\"" }
        if let v = n.value { s += " =\(v)" }
        for f in n.flags { s += " \(f)" }
        return s
    }

    public static func full(_ nodes: [UINode], header: String, cap: Int) -> (text: String, cut: Bool) {
        fit(header, nodes.map { line($0) }, cap: cap, unit: "nodes")
    }

    /// Landmarks and top-level nodes only, each with the number of nodes under it.
    public static func skeleton(_ nodes: [UINode], header: String, cap: Int) -> (text: String, cut: Bool) {
        var size = [Int](repeating: 0, count: nodes.count), stack: [Int] = []
        for i in nodes.indices + [nodes.count] {
            let depth = i < nodes.count ? nodes[i].depth : -1
            while let top = stack.last, nodes[top].depth >= depth { size[top] = i - top - 1; stack.removeLast() }
            stack.append(i)
        }
        let lines = nodes.indices.filter { nodes[$0].depth == 0 || UITreePruner.landmarks.contains(nodes[$0].role) }
            .map { line(nodes[$0]) + (size[$0] > 0 ? " (\(size[$0]) nodes)" : "") }
        return fit(header, lines, cap: cap, unit: "landmarks")
    }

    /// `!` new blockers first, then `+` added (with their subtrees), `~` changed, `-` removed.
    /// `refound` refs (moved to a re-created element by key) print as `~ … (re-found)`.
    public static func diff(_ d: UITreeDiff, old: [UINode], new: [UINode], header: String, cap: Int,
                            refound: Set<UIRef> = []) -> (text: String, cut: Bool) {
        let added = Set(d.added), changed = Set(d.changed).union(refound)
        var indent: [UIRef: Int] = [:], alerts: [String] = [], plus: [String] = [], tilde: [String] = []
        for n in new {
            if added.contains(n.ref) {
                let i = n.parent.flatMap { indent[$0].map { $0 + 1 } } ?? 0
                indent[n.ref] = i
                plus.append("+ " + line(n, indent: i))
                if blockers.contains(n.role) { alerts.append("! new \(n.role)" + (n.name.isEmpty ? "" : " \"\(n.name)\"")) }
            } else if changed.contains(n.ref) {
                tilde.append("~ " + line(n, indent: 0) + (refound.contains(n.ref) ? " (re-found)" : ""))
            }
        }
        return fit(header, alerts + plus + tilde + d.removed.map { "- \($0)" }, cap: cap, unit: "changes")
    }

    /// The nodes whose role, name or value contains `query`, each under its ancestor chain.
    public static func search(_ nodes: [UINode], query: String, header: String, cap: Int) -> (text: String, cut: Bool) {
        let q = query.lowercased()
        var index: [UIRef: Int] = [:], printed = Set<UIRef>(), lines: [String] = []
        for (i, n) in nodes.enumerated() { index[n.ref] = i }
        for n in nodes where !q.isEmpty && [n.role, n.name, n.value ?? ""].contains(where: { $0.lowercased().contains(q) }) {
            var chain: [UINode] = [], cursor: UINode? = n
            while let c = cursor, !printed.contains(c.ref) {
                chain.append(c)
                printed.insert(c.ref)
                cursor = c.parent.flatMap { index[$0] }.map { nodes[$0] }
            }
            lines += chain.reversed().map { line($0) }
        }
        return fit(header, lines.isEmpty ? ["no match for \"\(query)\""] : lines, cap: cap, unit: "matches")
    }

    /// Header plus as many lines as fit in `cap` tokens, then "… N more <unit> cut". Never over
    /// `cap`: when even the header and marker do not fit, the text is clamped.
    static func fit(_ header: String, _ lines: [String], cap: Int, unit: String) -> (text: String, cut: Bool) {
        let r = fitLines(header, lines, cap: cap, unit: unit)
        guard tokens(r.text) > cap else { return r }
        var out = "", bytes = 0
        for ch in r.text {
            bytes += String(ch).utf8.count
            if tokens(bytes: bytes) > cap { break }
            out.append(ch)
        }
        return (out, true)
    }

    static func fitLines(_ header: String, _ lines: [String], cap: Int, unit: String) -> (text: String, cut: Bool) {
        let marker = { (n: Int) in "… \(n) more \(unit) cut (token cap)" }
        let reserve = marker(lines.count).utf8.count + 1
        var text = header, bytes = header.utf8.count
        for (i, l) in lines.enumerated() {
            let next = bytes + 1 + l.utf8.count
            let last = i == lines.count - 1
            guard tokens(bytes: next + (last ? 0 : reserve)) <= cap else {
                return (text + "\n" + marker(lines.count - i), true)
            }
            text += "\n" + l
            bytes = next
        }
        return (text, false)
    }
}
