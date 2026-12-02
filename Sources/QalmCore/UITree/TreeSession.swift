public struct TreeLimits: Sendable, Equatable {
    public var fullTokens = 2_000, diffTokens = 800, searchTokens = 400
    public var settleCap: Duration = .milliseconds(1_500)
    public var walk = WalkBudget()
    /// Revisions kept for `changes(since:)`; older ones answer with a full tree.
    public var retainedRevisions = 4
    public init() {}
}

/// The one snapshot, diff and stable-ref implementation for every source (§0A.1): mirror, `rev`,
/// resolve → re-read → act → settle → re-walk → diff → judge by code. Public calls run one at a
/// time, in arrival order, so a slow walk can never be applied after a newer one. It does nothing
/// between calls: no timers, no polling; settling is the source's event-driven `settle(cap:)`.
public actor TreeSession<Source: PerceptionSource & ActionDriver> {
    public nonisolated let source: Source
    public let limits: TreeLimits
    public private(set) var rev = 0
    private var table = RefTable<SourceIdentity>()
    private var nodes: [UINode] = []
    /// What the model last saw: the baseline of the next diff.
    private var seen: [UINode] = []
    private var history: [(rev: Int, nodes: [UINode])] = []
    private var epoch: String?
    private var truncated = false
    /// Refs moved to a re-created element by key: marked in the next output, reported by the next act on them.
    private var refound = Set<UIRef>(), unreported = Set<UIRef>()
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(source: Source, limits: TreeLimits = TreeLimits()) {
        self.source = source
        self.limits = limits
    }

    public func read(_ query: TreeQuery) async throws -> UIObservation {
        await enter()
        defer { leave() }
        if case .crop(let ref, let maxEdge) = query {
            guard let id = table.identity(of: ref.raw) else { throw UITreeError.stale(ref) }
            let jpeg = try await source.crop(id, maxEdge: maxEdge)
            return UIObservation(rev: rev, kind: .crop, text: "rev \(rev) crop of \(ref)", cut: false, jpeg: jpeg)
        }
        let baseline = seen
        let navigated = try await refresh()
        switch query {
        case .search(let q):
            return observe(.search, UITreeSerializer.search(nodes, query: q, header: header(), cap: limits.searchTokens))
        case .diff where !baseline.isEmpty && !navigated:
            return diffSinceSeen(baseline, header())
        case .skeleton:
            seen = nodes
            return observe(.skeleton, UITreeSerializer.skeleton(nodes, header: header(), cap: limits.fullTokens))
        default:
            seen = nodes
            return fullOrSkeleton(header())
        }
    }

    /// Acts on `ref` (nil: the source's own target, e.g. the page). The live target must still
    /// have the key the ref was given, and with `binding` (the facts digest the call was prepared
    /// and confirmed against) that digest too, or nothing is done. A ref never resolves to another
    /// element; a re-created one is found again only by a unique key match, and the outcome says so.
    public func act(_ ref: UIRef?, _ action: UIAction, binding: String?) async throws -> UIOutcome {
        await enter()
        defer { leave() }
        var target: SourceIdentity?, rebound = false, label = ""
        if let ref {
            let refused = binding == nil ? UITreeError.stale(ref) : UITreeError.targetChanged(ref)
            if ref.raw < table.epochStart {
                _ = try await refresh()
                throw pageChanged(ref)
            }
            guard let id = table.identity(of: ref.raw), let key = table.key(of: ref.raw) else { throw refused }
            let facts: TargetFacts
            do {
                facts = try await source.facts(id)
                target = id
            } catch UITreeError.targetGone {
                _ = try await refresh()
                if ref.raw < table.epochStart { throw pageChanged(ref) }
                guard let now = table.identity(of: ref.raw), now != id else { throw refused }
                do { facts = try await source.facts(now) } catch UITreeError.targetGone { throw refused }
                (target, rebound) = (now, true)
            }
            guard facts.key == key, binding.map({ $0 == facts.digest }) ?? true else { throw UITreeError.targetChanged(ref) }
            rebound = rebound || unreported.remove(ref) != nil
            label = " \(ref)" + (facts.name.isEmpty ? "" : " \"\(facts.name)\"")
        }
        let baseline = seen.isEmpty ? nodes : seen
        let report = try await source.perform(target, action)
        guard report.ok else { throw UITreeError.actionFailed(report.reason ?? "the action did not run") }
        let settled = await source.settle(cap: limits.settleCap)
        let navigated = try await refresh() || settled.navigated
        let d = UITreeDiff(old: baseline, new: nodes)
        let now = Set(nodes.map(\.ref)), added = Set(d.added)
        let effect: UIOutcome.Effect =
            navigated ? .navigated
            : d.isEmpty ? .noChange
            : nodes.contains(where: { added.contains($0.ref) && UITreeSerializer.blockers.contains($0.role) }) ? .unexpected
            : ref.map { r in !now.contains(r) && baseline.contains { $0.ref == r } } == true ? .gone
            : .changed
        let head = "rev \(rev) after \(action.name)\(label): \(effect.rawValue)"
            + (rebound ? " (ref re-resolved by key to a re-created element)" : "")
        let observation: UIObservation
        if navigated { seen = nodes; observation = fullOrSkeleton(head) } else { observation = diffSinceSeen(baseline, head) }
        return UIOutcome(effect: effect, observation: observation, readback: report.readback, rebound: rebound)
    }

    /// What changed since `old` (verifier evidence); a full tree when `old` is no longer retained.
    public func changes(since old: Int) async throws -> UIObservation {
        await enter()
        defer { leave() }
        let base = history.last { $0.rev == old }?.nodes
        _ = try await refresh()
        guard let base else { return fullOrSkeleton(header()) }
        let d = UITreeDiff(old: base, new: nodes)
        return observe(.diff, UITreeSerializer.diff(d, old: base, new: nodes, header: header() + " since \(old)",
                                                    cap: limits.diffTokens, refound: refound))
    }

    /// The ref of the one live element with `key` (recipes address by key, never by ref).
    public func resolve(key: String) async throws -> UIRef? {
        await enter()
        defer { leave() }
        _ = try await refresh()
        let matches = nodes.filter { $0.key == key }
        return matches.count == 1 ? matches[0].ref : nil
    }

    /// Refs moved by key and not yet reported by an act (for tests).
    var pendingRebinds: Int { unreported.count }

    /// The new page for a ref from before a navigation; the model has now seen it.
    private func pageChanged(_ ref: UIRef) -> UITreeError {
        seen = nodes
        return .pageChanged(ref, newTree: fullOrSkeleton(header()).text)
    }

    private func enter() async {
        if busy { await withCheckedContinuation { waiting.append($0) } } else { busy = true }
    }

    private func leave() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }

    /// Re-walks and replaces the mirror; `rev` moves only when something changed. Returns whether
    /// the epoch changed (every old ref is then retired).
    private func refresh() async throws -> Bool {
        let tree = try await source.walk(root: nil, budget: limits.walk).uniqued()
        let navigated = epoch != nil && epoch != tree.epoch
        let (refs, rebound) = table.assign(tree.nodes.map { ($0.id, $0.key) }, epoch: tree.epoch)
        if navigated { (refound, unreported) = ([], []) }
        let moved = rebound.map { UIRef($0) }
        // Only live refs stay pending, so the sets never outgrow the table.
        let live = { (r: UIRef) in self.table.identity(of: r.raw) != nil }
        (refound, unreported) = (refound.union(moved).filter(live), unreported.union(moved).filter(live))
        let old = nodes
        (nodes, epoch, truncated) = (UITreePruner.prune(tree, refs: refs), tree.epoch, tree.truncated)
        if rev == 0 || navigated || !rebound.isEmpty || !UITreeDiff(old: old, new: nodes).isEmpty {
            rev += 1
            history.append((rev, nodes))
            if history.count > limits.retainedRevisions { history.removeFirst() }
        }
        return navigated
    }

    /// The diff from what the model last saw, with re-found refs marked; the model has now seen it.
    private func diffSinceSeen(_ baseline: [UINode], _ head: String) -> UIObservation {
        let d = UITreeDiff(old: baseline, new: nodes)
        let present = Set(nodes.map(\.ref))
        let marked = observe(.diff, UITreeSerializer.diff(d, old: baseline, new: nodes, header: head, cap: limits.diffTokens,
                                                          refound: refound.intersection(present)))
        (seen, refound) = (nodes, [])
        return marked
    }

    private func header() -> String { "rev \(rev)" + (truncated ? " · walk truncated" : "") }

    private func observe(_ kind: UIObservation.Kind, _ r: (text: String, cut: Bool)) -> UIObservation {
        UIObservation(rev: rev, kind: kind, text: r.text, cut: r.cut)
    }

    /// The full tree, or a skeleton when the full tree is over the cap.
    private func fullOrSkeleton(_ head: String) -> UIObservation {
        refound = []
        let full = UITreeSerializer.full(nodes, header: head, cap: limits.fullTokens)
        if !full.cut { return observe(.full, full) }
        return observe(.skeleton, UITreeSerializer.skeleton(nodes, header: head, cap: limits.fullTokens))
    }
}
