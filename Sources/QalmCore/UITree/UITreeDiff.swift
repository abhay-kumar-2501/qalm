/// A ref-keyed diff in O(n + m) time (§0B.2): one hash lookup per node, set differences for
/// added and removed, a parent comparison for moved, one child-order list per parent for
/// reordering. No tree edit distance.
public struct UITreeDiff: Sendable, Equatable {
    /// In new pre-order (added, changed: line, parent or child order differs) or old pre-order (removed).
    public var added: [UIRef] = [], removed: [UIRef] = [], changed: [UIRef] = []
    /// Hash-map operations performed; tests assert it grows linearly.
    public var operations = 0
    public var isEmpty: Bool { added.isEmpty && removed.isEmpty && changed.isEmpty }

    public init(old: [UINode], new: [UINode]) {
        var before: [UIRef: UINode] = [:], after: [UIRef: UINode] = [:]
        var oldKids: [UIRef: [UIRef]] = [:], newKids: [UIRef: [UIRef]] = [:]
        for n in old { before[n.ref] = n; if let p = n.parent { oldKids[p, default: []].append(n.ref) } }
        for n in new { after[n.ref] = n; if let p = n.parent { newKids[p, default: []].append(n.ref) } }
        var ops = 2 * (old.count + new.count)
        // Children kept under the same parent on both sides, in each side's order.
        func common(_ kids: [UIRef]?, _ other: [UIRef: UINode], _ parent: UIRef) -> [UIRef] {
            (kids ?? []).filter { ops += 1; return other[$0]?.parent == parent }
        }
        for n in new {
            ops += 1
            guard let o = before[n.ref] else { added.append(n.ref); continue }
            if o.parent != n.parent || o.role != n.role || o.name != n.name || o.value != n.value || o.flags != n.flags
                || common(oldKids[n.ref], after, n.ref) != common(newKids[n.ref], before, n.ref) {
                changed.append(n.ref)
            }
        }
        for n in old where after[n.ref] == nil { removed.append(n.ref) }
        operations = ops + old.count
    }
}
