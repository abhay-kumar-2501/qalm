/// The pruning rules of UI-tree design §1.3 over common role words, as one O(n) post-order pass.
/// Pure: the same tree always gives the same nodes.
public enum UITreePruner {
    public static let maxName = 80, maxValue = 120
    static let decorative: Set<String> = ["scrollbar", "splitter", "growarea", "ruler", "matte", "handle", "separator"]
    static let actionable: Set<String> = ["button", "link", "field", "textbox", "search", "checkbox", "radio", "switch",
                                          "popup", "combobox", "slider", "tab", "menuitem", "item", "option", "stepper"]
    public static let landmarks: Set<String> = ["window", "sheet", "dialog", "alert", "popover", "toolbar", "tabgroup",
                                                "table", "outline", "list", "menu", "webarea", "heading", "main",
                                                "navigation", "form", "region", "frame"]
    static let mergesLabel: Set<String> = ["button", "cell", "row", "menuitem", "item", "link", "tab"]

    /// `refs[i]` is the ref of `tree.nodes[i]`; ids must be unique (`RawTree.uniqued()`). Nodes
    /// come back in pre-order with their depth. Iterative, so any depth is safe; a node is visited
    /// at most once, so a cycle cannot loop.
    public static func prune(_ tree: RawTree, refs: [Int]) -> [UINode] {
        let nodes = tree.nodes
        var children: [SourceIdentity: [Int]] = [:]
        var roots: [Int] = []
        let known = Set(nodes.map(\.id))
        for (i, node) in nodes.enumerated() {
            if let parent = node.parent, known.contains(parent) { children[parent, default: []].append(i) } else { roots.append(i) }
        }
        // Post-order: `lifted[i]` is what node i hands its parent (itself, or its hoisted kids).
        var lifted = [[Int]](repeating: [], count: nodes.count), kept = lifted
        var names = nodes.map(\.name), visited = [Bool](repeating: false, count: nodes.count)
        var stack = roots.reversed().map { ($0, false) }
        while let (i, done) = stack.popLast() {
            let node = nodes[i]
            if !done {
                guard !visited[i] else { continue }
                visited[i] = true
                if decorative.contains(node.role) || (node.role == "image" && node.name.isEmpty) { continue }
                stack.append((i, true))
                for c in (children[node.id] ?? []).reversed() where !visited[c] { stack.append((c, false)) }
                continue
            }
            var kids = (children[node.id] ?? []).flatMap { lifted[$0] }
            if names[i].isEmpty, mergesLabel.contains(node.role), kids.count == 1, kept[kids[0]].isEmpty,
               nodes[kids[0]].role == "text" {
                names[i] = names[kids[0]]
                kids = []
            }
            let hasText = !names[i].isEmpty || node.value != nil
            let keep = actionable.contains(node.role) || hasText || landmarks.contains(node.role) || node.flags.contains("opaque")
            if !keep || (!hasText && !actionable.contains(node.role) && kids.count == 1) { lifted[i] = kids; continue }
            (kept[i], lifted[i]) = (kids, [i])
        }
        var out: [UINode] = []
        var pending = roots.flatMap { lifted[$0] }.reversed().map { ($0, UIRef?.none, 0) }
        while let (i, parent, depth) = pending.popLast() {
            let n = nodes[i]
            let extras = n.extra.sorted { $0.key < $1.key }.map { $0.key == "offsite" ? "→\($0.value)" : "\($0.key)=\($0.value)" }
            let value = n.flags.contains("secure") ? nil : n.value.map { cap($0, maxValue, counted: true) }
            out.append(UINode(ref: UIRef(refs[i]), parent: parent, depth: depth, role: n.role, name: cap(names[i], maxName, counted: false),
                              value: value, flags: n.flags + extras, key: n.key))
            pending += kept[i].reversed().map { ($0, UIRef(refs[i]), depth + 1) }
        }
        return out
    }

    static func cap(_ s: String, _ limit: Int, counted: Bool) -> String {
        guard s.count > limit else { return s }
        return String(s.prefix(limit)) + (counted ? "… (+\(s.count - limit) chars)" : "…")
    }
}
