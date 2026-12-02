import Foundation
import Testing
@testable import QalmCore

/// The cases of `AXStableRefTests` (PR #41), on the generic `RefTable` and `TreeSession`, plus
/// the key-rebind and epoch rules and seeded property tests.
@Suite struct RefTableTests {
    /// window "Export" > [field "To", button "Share", button "Cancel"]: refs 1, 2, 3, 4.
    let window = raw("w", nil, "window", "Export")
    let to = raw("to", "w", "field", "To")
    let share = raw("share", "w", "button", "Share")
    let cancel = raw("cancel", "w", "button", "Cancel")
    var sheet: [RawUINode] { [window, to, share, cancel] }

    private func walk(_ table: inout RefTable<SourceIdentity>, _ nodes: [RawUINode], epoch: String = "e1") -> [String: Int] {
        let refs = table.assign(nodes.map { ($0.id, $0.key) }, epoch: epoch).refs
        return Dictionary(zip(nodes.map(\.name), refs), uniquingKeysWith: { a, _ in a })
    }

    // MARK: Ported from AXStableRefTests

    @Test func refsAreStableAcrossWalks() {
        var table = RefTable<SourceIdentity>()
        let first = walk(&table, sheet)
        #expect(first == ["Export": 1, "To": 2, "Share": 3, "Cancel": 4])
        // A new control appears before the others: nothing already seen is renumbered.
        let help = raw("help", "w", "button", "Help")
        let second = walk(&table, [window, help, to, share, cancel])
        #expect(second == ["Export": 1, "Help": 5, "To": 2, "Share": 3, "Cancel": 4])
        // The same element whose value changes keeps its ref.
        var typed = to
        typed.value = "ana@example.com"
        #expect(walk(&table, [window, help, typed, share, cancel]) == second)
    }

    @Test func aRefTableNeverHandsOutAnOldRef() {
        var table = RefTable<SourceIdentity>()
        var seen = Set<Int>()
        for i in 0..<50 {
            let ref = table.ref(for: SourceIdentity("e\(i)"), key: "button|B\(i % 3)|window")
            #expect(seen.insert(ref).inserted)
            if i.isMultiple(of: 2) { table.retire(ref) }
        }
        #expect(table.nextRef == 51)
    }

    @Test func aDepthFirstCutKeepsParentsWithTheirChildren() {
        let rows = (0..<3_050).map { raw("r\($0)", "t", "row", "Row \($0)") }
        let nodes = [raw("big", nil, "window", "Big"), raw("t", "big", "table", "Table")] + rows + [raw("done", "big", "button", "Done")]
        let pruned = UITreePruner.prune(RawTree(epoch: "e", nodes: nodes), refs: Array(1...nodes.count))
        let out = UITreeSerializer.full(pruned, header: "rev 1", cap: 2_000)
        #expect(out.cut && UITreeSerializer.tokens(out.text) <= 2_000)
        let lines = out.text.split(separator: "\n").map(String.init)
        #expect(Array(lines[1...3]) == ["1 window \"Big\"", " 2 table \"Table\"", "  3 row \"Row 0\""])
        #expect(lines.last?.hasSuffix("more nodes cut (token cap)") == true)
    }

    // MARK: Key rebinding and epochs

    @Test func aRecreatedElementIsReboundOnlyOnAUniqueKeyMatch() {
        var table = RefTable<SourceIdentity>()
        _ = walk(&table, sheet)
        // Every identity replaced, keys the same: refs follow by key.
        let recreated = sheet.map { n in var m = n; m.id = SourceIdentity(n.id.raw + "'"); return m }
        let result = table.assign(recreated.map { ($0.id, $0.key) }, epoch: "e1")
        #expect(result.refs == [1, 2, 3, 4] && result.rebound == [1, 2, 3, 4])
        #expect(table.identity(of: 3) == "share'")
        // Two new identities with the vanished key: ambiguous, so no rebind.
        let twins = [recreated[0], recreated[1], raw("s1", "w", "button", "Share"), raw("s2", "w", "button", "Share")]
        let ambiguous = table.assign(twins.map { ($0.id, $0.key) }, epoch: "e1")
        #expect(ambiguous.rebound.isEmpty && ambiguous.refs == [1, 2, 5, 6])
        #expect(table.identity(of: 3) == "share'")
    }

    @Test func aNewEpochRetiresEveryRef() async throws {
        var table = RefTable<SourceIdentity>()
        _ = walk(&table, sheet)
        let refs = walk(&table, sheet, epoch: "e2")
        #expect(refs == ["Export": 5, "To": 6, "Share": 7, "Cancel": 8])
        #expect((1...4).allSatisfy { table.identity(of: $0) == nil })
    }

    /// Rows A, B, C each hold a "Delete" button. Scrolling drops A and brings in D: D's button
    /// must get a new ref, never A's.
    @Test func aSiblingWithTheSameKeyIsNeverRebound() {
        var table = RefTable<SourceIdentity>()
        func rows(_ names: [String]) -> [(id: SourceIdentity, key: String)] {
            names.flatMap { [(SourceIdentity($0), "row|\($0)"), (SourceIdentity("\($0).del"), "button|Delete")] }
        }
        let first = table.assign(rows(["A", "B", "C"]), epoch: "e").refs
        let second = table.assign(rows(["B", "C", "D"]), epoch: "e")
        #expect(second.rebound.isEmpty)
        #expect(second.refs.suffix(1) != [first[1]] && table.identity(of: first[1]) == "A.del")
        #expect(second.refs == [first[2], first[3], first[4], first[5], 7, 8])
    }

    @Test func theLeastRecentlySeenRefsAreRetiredPastTheCapNeverOnesOnScreen() {
        var table = RefTable<SourceIdentity>(maxRetained: 10)
        let a = table.assign((0..<8).map { (SourceIdentity("a\($0)"), "a|\($0)") }, epoch: "e").refs
        let b = table.assign((0..<8).map { (SourceIdentity("b\($0)"), "b|\($0)") }, epoch: "e").refs
        #expect(table.liveRefCount == 10)
        #expect(b.allSatisfy { table.identity(of: $0) != nil })
        #expect(a.filter { table.identity(of: $0) != nil } == [7, 8])
        // A walk bigger than the cap keeps every ref it shows.
        let big = table.assign((0..<12).map { (SourceIdentity("c\($0)"), "c|\($0)") }, epoch: "e").refs
        #expect(big.allSatisfy { table.identity(of: $0) != nil } && table.liveRefCount == 12)
    }

    // MARK: Properties (seeded)

    /// Scrolling lists of rows, each with a duplicate-keyed "Delete" button, where any element may
    /// be re-created between walks: every identity a ref ever names is the same logical element.
    @Test func aRebindAlwaysLandsOnTheSameLogicalElement() {
        for seed in 0..<200 {
            var rng = SeededRNG(seed: UInt64(seed))
            var table = RefTable<SourceIdentity>()
            var ids: [String: String] = [:], logical: [String: String] = [:], owner: [Int: String] = [:]
            var start = 0, made = 0
            for _ in 0..<30 {
                start = max(0, min(40, start + Int.random(in: -3...3, using: &rng)))
                var items: [(id: SourceIdentity, key: String)] = []
                for row in start..<(start + 10) {
                    for (part, key) in [("row", "row|Row \(row)"), ("del", "button|Delete")] {
                        let name = "\(row).\(part)"
                        if ids[name] == nil || Int.random(in: 0..<3, using: &rng) == 0 {
                            made += 1
                            ids[name] = "x\(made)"
                            logical["x\(made)"] = name
                        }
                        items.append((SourceIdentity(ids[name]!), key))
                    }
                }
                let refs = table.assign(items, epoch: "e").refs
                for (item, ref) in zip(items, refs) {
                    let element = logical[item.id.raw]!
                    #expect(owner[ref, default: element] == element, "seed \(seed): ref \(ref) moved from \(owner[ref]!) to \(element)")
                    owner[ref] = element
                }
            }
        }
    }


    /// Random walks: a ref keeps one key for life, moves to another identity only by a rebind on
    /// that key, is unique within a walk, and new refs are always above every earlier one.
    @Test func aRefNeverResolvesToADifferentElement() {
        for seed in 0..<200 {
            var rng = SeededRNG(seed: UInt64(seed))
            var table = RefTable<SourceIdentity>()
            var live: [(id: String, key: String)] = (0..<20).map { ("n\($0)", "item|\(Int.random(in: 0..<12, using: &rng))") }
            var next = 20, maxRef = 0
            var owner: [Int: (id: String, key: String)] = [:]
            for _ in 0..<30 {
                live.removeAll { _ in Int.random(in: 0..<6, using: &rng) == 0 }
                for i in live.indices where Int.random(in: 0..<10, using: &rng) == 0 { live[i].key = "item|\(Int.random(in: 0..<12, using: &rng))" }
                for _ in 0..<Int.random(in: 0..<6, using: &rng) { live.append(("n\(next)", "item|\(Int.random(in: 0..<12, using: &rng))")); next += 1 }
                live.shuffle(using: &rng)
                let (refs, rebound) = table.assign(live.map { (SourceIdentity($0.id), $0.key) }, epoch: "e")
                #expect(Set(refs).count == refs.count)
                let floor = maxRef
                for (item, ref) in zip(live, refs) {
                    if let before = owner[ref] {
                        #expect(before.key == item.key, "seed \(seed): ref \(ref) changed key")
                        if before.id != item.id { #expect(rebound.contains(ref), "seed \(seed): ref \(ref) moved without a rebind") }
                    } else {
                        #expect(ref > floor, "seed \(seed): ref \(ref) reused")
                    }
                    owner[ref] = item
                    maxRef = max(maxRef, ref)
                }
            }
        }
    }

    @Test func aRecreatedListKeepsItsRefs() {
        for seed in 0..<200 {
            var rng = SeededRNG(seed: UInt64(seed))
            var table = RefTable<SourceIdentity>()
            let count = Int.random(in: 1..<200, using: &rng)
            let keys = (0..<count).map { "row|\($0)" }
            let first = table.assign(keys.enumerated().map { (SourceIdentity("a\($0.offset)"), $0.element) }, epoch: "e").refs
            let byKey = Dictionary(uniqueKeysWithValues: zip(keys, first))
            let shuffled = keys.shuffled(using: &rng)
            let again = table.assign(shuffled.enumerated().map { (SourceIdentity("b\($0.offset)"), $0.element) }, epoch: "e")
            #expect(again.refs == shuffled.map { byKey[$0]! }, "seed \(seed)")
            #expect(again.rebound.count == count && table.nextRef == count + 1)
        }
    }

    @Test func aNavigationRetiresAllRefsAndNewRefsAreFresh() {
        for seed in 0..<100 {
            var rng = SeededRNG(seed: UInt64(seed))
            var table = RefTable<SourceIdentity>()
            let items = (0..<Int.random(in: 1..<100, using: &rng)).map { (SourceIdentity("n\($0)"), "k|\($0)") }
            let old = table.assign(items, epoch: "page1").refs
            let new = table.assign(items.shuffled(using: &rng), epoch: "page2").refs
            #expect(old.allSatisfy { table.identity(of: $0) == nil }, "seed \(seed)")
            #expect(new.min()! > old.max()!, "seed \(seed)")
        }
    }
}
