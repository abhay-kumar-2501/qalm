/// One task's refs (UI-tree design §1.4; the rules of `AXRefSession`, generalised). A ref comes
/// from one counter that nothing resets. It is assigned the first time an identity is seen and
/// stays with it while it is the same identity with the same `key`. A ref is never reused: when
/// its identity's key changes the ref is retired, so a stale ref can only fail, never mean another
/// element. Walks only add refs. Two additions over `AXRefSession`: within an epoch, a ref whose
/// identity vanished moves to a new identity only when its key occurs exactly once in the previous
/// walk and exactly once in this one; and a new epoch (navigation, new window) retires every ref.
/// `ID` must be unique per live element.
public struct RefTable<ID: Hashable> {
    struct Entry { var id: ID, key: String, seen: Int }

    /// Past this many live refs the least recently seen are retired (they then fail as stale;
    /// never reused). A ref seen in the latest walk is never retired this way.
    public let maxRetained: Int
    public private(set) var nextRef = 1
    public private(set) var epoch: String?
    /// The first ref of the current epoch: anything below it is from before the navigation.
    public private(set) var epochStart = 1
    private var entries: [Int: Entry] = [:]
    private var byID: [ID: Int] = [:]
    /// The refs and keys of the last walk: the only rebind candidates, so a walk costs O(n + m).
    private var lastWalk: [(ref: Int, key: String)] = []
    /// Sightings in time order, for least-recently-seen retirement; stale records are skipped.
    private var sightings: [(ref: Int, tick: Int)] = []
    private var head = 0, tick = 0

    public init(maxRetained: Int = 20_000) { self.maxRetained = maxRetained }

    public var liveRefCount: Int { entries.count }
    public func identity(of ref: Int) -> ID? { entries[ref]?.id }
    public func key(of ref: Int) -> String? { entries[ref]?.key }
    public func ref(of id: ID) -> Int? { byID[id] }

    /// The ref for `id`: its existing ref while the key is unchanged, else a new one (retiring
    /// the old ref of the same identity).
    public mutating func ref(for id: ID, key: String) -> Int {
        tick += 1
        var ref = byID[id] ?? 0
        if ref != 0, entries[ref]?.key != key { retire(ref); ref = 0 }
        if ref == 0 { ref = mint(id, key) }
        see(ref)
        evict()
        return ref
    }

    /// Retires a ref for good.
    public mutating func retire(_ ref: Int) {
        guard let entry = entries.removeValue(forKey: ref) else { return }
        if byID[entry.id] == ref { byID[entry.id] = nil }
    }

    /// Retires every ref (navigation). The counter continues, so new refs are fresh numbers.
    public mutating func retireAll() {
        entries.removeAll(keepingCapacity: true)
        byID.removeAll(keepingCapacity: true)
        (lastWalk, sightings, head, epochStart) = ([], [], 0, nextRef)
    }

    /// Assigns refs for one walk, in walk order. Returns each item's ref and the refs that moved
    /// to a re-created element by key.
    public mutating func assign(_ items: [(id: ID, key: String)], epoch: String) -> (refs: [Int], rebound: Set<Int>) {
        if epoch != self.epoch {
            if self.epoch != nil { retireAll() }
            self.epoch = epoch
        }
        tick += 1
        var refs = [Int](repeating: 0, count: items.count)
        var now: [String: Int] = [:], before: [String: Int] = [:], fresh: [String: Int] = [:]
        for item in items { now[item.key, default: 0] += 1 }
        for old in lastWalk { before[old.key, default: 0] += 1 }
        for (i, item) in items.enumerated() {
            if let ref = byID[item.id], entries[ref]?.key == item.key { refs[i] = ref; continue }
            if let ref = byID[item.id] { retire(ref) }
            fresh[item.key] = i
        }
        let present = Set(refs)
        var rebound = Set<Int>()
        for old in lastWalk where before[old.key] == 1 && now[old.key] == 1 && !present.contains(old.ref) {
            guard let i = fresh[old.key], let entry = entries[old.ref] else { continue }
            if byID[entry.id] == old.ref { byID[entry.id] = nil }
            entries[old.ref]?.id = items[i].id
            byID[items[i].id] = old.ref
            refs[i] = old.ref
            rebound.insert(old.ref)
        }
        for i in refs.indices {
            if refs[i] == 0 { refs[i] = mint(items[i].id, items[i].key) }
            see(refs[i])
        }
        lastWalk = zip(refs, items).map { ($0, $1.key) }
        evict()
        return (refs, rebound)
    }

    private mutating func mint(_ id: ID, _ key: String) -> Int {
        let ref = nextRef
        nextRef += 1
        entries[ref] = Entry(id: id, key: key, seen: 0)
        byID[id] = ref
        return ref
    }

    private mutating func see(_ ref: Int) {
        guard entries[ref]?.seen != tick else { return }
        entries[ref]?.seen = tick
        sightings.append((ref, tick))
    }

    /// Retires the least recently seen refs past the cap, never one seen at the current tick.
    /// Amortised O(1) per sighting: each record is consumed or compacted away once.
    private mutating func evict() {
        while entries.count > maxRetained, head < sightings.count, sightings[head].tick < tick {
            let s = sightings[head]
            head += 1
            if entries[s.ref]?.seen == s.tick { retire(s.ref) }
        }
        if head > sightings.count / 2 || sightings.count > 4 * max(entries.count, 256) {
            sightings = sightings[head...].filter { entries[$0.ref]?.seen == $0.tick }
            head = 0
        }
    }
}

extension RefTable: Sendable where ID: Sendable {}
extension RefTable.Entry: Sendable where ID: Sendable {}
