import Foundation
import Testing
@testable import QalmCore

/// Pruner, serialiser caps and the O(n + m) diff.
@Suite struct UITreeSerializerTests {
    /// A random pre-order tree of `count` nodes with refs 1...count.
    static func randomNodes(_ count: Int, rng: inout SeededRNG) -> [UINode] {
        let roles = ["button", "link", "text", "field", "list", "row", "dialog", "heading"]
        var nodes: [UINode] = [], stack: [UINode] = []
        for i in 1...count {
            while stack.count > 1, Int.random(in: 0..<3, using: &rng) == 0 { stack.removeLast() }
            let parent = stack.last
            let role = roles.randomElement(using: &rng)!
            let name = String(repeating: "word ", count: Int.random(in: 0..<6, using: &rng)) + "\(i)"
            let node = UINode(ref: UIRef(i), parent: parent?.ref, depth: (parent?.depth ?? -1) + 1, role: role, name: name,
                              value: nil, flags: [], key: "\(role)|\(name)")
            nodes.append(node)
            if ["list", "dialog", "row"].contains(role) || stack.isEmpty { stack.append(node) }
        }
        return nodes
    }

    @Test func pruningHoistsMergesCollapsesAndCaps() {
        let long = String(repeating: "x", count: 200)
        let tree = RawTree(epoch: "e", nodes: [
            raw("w", nil, "window", "Main"),
            raw("g", "w", "group"),                                   // transparent
            raw("b", "g", "button"), raw("bt", "b", "text", "Save"),  // label merge
            raw("sb", "w", "scrollbar", "Scroll"),                    // decorative
            raw("c", "w", "group"), raw("c2", "c", "list"), raw("f", "c2", "field", "Note", value: long),  // chain collapse
            raw("p", "w", "field", "Password", value: "hunter2", flags: ["secure"]),
            RawUINode(id: "l", parent: "w", role: "link", name: "Help", key: "link|Help", extra: ["offsite": "help.example"]),
        ])
        let nodes = UITreePruner.prune(tree, refs: Array(1...tree.nodes.count))
        #expect(UITreeSerializer.full(nodes, header: "rev 1", cap: 2_000).text == """
            rev 1
            1 window "Main"
             3 button "Save"
             8 field "Note" =\(String(repeating: "x", count: 120))… (+80 chars)
             9 field "Password" secure
             10 link "Help" →help.example
            """)
    }

    @Test func everyOutputStaysUnderItsCapAndSaysWhatWasCut() {
        var rng = SeededRNG(seed: 7)
        for _ in 0..<150 {
            let nodes = Self.randomNodes(Int.random(in: 1..<600, using: &rng), rng: &rng)
            let cap = Int.random(in: 30..<1_500, using: &rng)
            var changed = nodes.filter { _ in Int.random(in: 0..<4, using: &rng) != 0 }
            for i in changed.indices where Int.random(in: 0..<5, using: &rng) == 0 { changed[i].name += " (new)" }
            let d = UITreeDiff(old: nodes, new: changed)
            let outputs = [UITreeSerializer.full(nodes, header: "rev 1", cap: cap),
                           UITreeSerializer.skeleton(nodes, header: "rev 1", cap: cap),
                           UITreeSerializer.diff(d, old: nodes, new: changed, header: "rev 2", cap: cap),
                           UITreeSerializer.search(nodes, query: "word", header: "rev 1", cap: cap)]
            for out in outputs {
                #expect(UITreeSerializer.tokens(out.text) <= cap)
                #expect(out.cut == out.text.hasSuffix("cut (token cap)"))
            }
            #expect(UITreeSerializer.full(nodes, header: "rev 1", cap: cap) == outputs[0])
        }
    }

    @Test func skeletonListsLandmarksWithCountsAndSearchKeepsTheChain() {
        let tree = RawTree(epoch: "e", nodes: [
            raw("w", nil, "window", "Mail"), raw("t", "w", "table", "Inbox"),
            raw("r1", "t", "row", "Invoice 1041"), raw("r2", "t", "row", "Lunch"), raw("x", "w", "button", "Export"),
        ])
        let nodes = UITreePruner.prune(tree, refs: [1, 2, 3, 4, 5])
        #expect(UITreeSerializer.skeleton(nodes, header: "rev 1", cap: 500).text
                == "rev 1\n1 window \"Mail\" (4 nodes)\n 2 table \"Inbox\" (2 nodes)")
        #expect(UITreeSerializer.search(nodes, query: "invoice", header: "rev 1", cap: 500).text
                == "rev 1\n1 window \"Mail\"\n 2 table \"Inbox\"\n  3 row \"Invoice 1041\"")
    }

    @Test func aDiffFindsAddedRemovedChangedMovedAndReordered() {
        func n(_ ref: Int, _ parent: Int?, _ name: String, role: String = "button") -> UINode {
            UINode(ref: UIRef(ref), parent: parent.map { UIRef($0) }, depth: parent == nil ? 0 : 1, role: role, name: name,
                   value: nil, flags: [], key: name)
        }
        let old = [n(1, nil, "Win", role: "window"), n(2, 1, "A"), n(3, 1, "B"), n(4, 1, "C"), n(5, 1, "D")]
        let new = [n(1, nil, "Win", role: "window"), n(3, 1, "B"), n(2, 1, "A"), n(4, 1, "C!"), n(6, 1, "Alert", role: "alert")]
        let d = UITreeDiff(old: old, new: new)
        #expect(d.added == [6] && d.removed == [5] && d.changed == [1, 4])
        #expect(UITreeSerializer.diff(d, old: old, new: new, header: "rev 2", cap: 800).text
                == "rev 2\n! new alert \"Alert\"\n+ 6 alert \"Alert\"\n~ 1 window \"Win\"\n~ 4 button \"C!\"\n- 5")
    }

    @Test func aVeryDeepTreeIsPrunedWithoutRecursion() {
        let depth = 5_000
        let nodes = (0..<depth).map { raw("n\($0)", $0 == 0 ? nil : "n\($0 - 1)", $0.isMultiple(of: 2) ? "group" : "list", "L\($0)") }
        let pruned = UITreePruner.prune(RawTree(epoch: "e", nodes: nodes), refs: Array(1...depth))
        #expect(pruned.count == depth && pruned.last?.depth == depth - 1)
        // A cycle and an orphan chain are visited at most once.
        let cycle = [raw("a", "b", "button", "A"), raw("b", "a", "button", "B"), raw("r", nil, "window", "W")]
        #expect(UITreePruner.prune(RawTree(epoch: "e", nodes: cycle), refs: [1, 2, 3]).map(\.ref) == [3])
    }

    @Test func theCapHoldsEvenWhenTheHeaderDoesNotFit() {
        let nodes = [UINode(ref: 1, parent: nil, depth: 0, role: "button", name: "Save", value: nil, flags: [], key: "k")]
        for cap in [0, 1, 3, 8] {
            let out = UITreeSerializer.full(nodes, header: "rev 12 after press 7 \"A long button name\": changed", cap: cap)
            #expect(UITreeSerializer.tokens(out.text) <= cap && out.cut)
        }
    }

    /// O(n + m): ten times the nodes is about ten times the operations, never a square.
    @Test func theDiffIsLinear() {
        func ops(_ count: Int) -> (Int, Duration) {
            var rng = SeededRNG(seed: 42)
            let old = Self.randomNodes(count, rng: &rng)
            var new = old.filter { _ in Int.random(in: 0..<10, using: &rng) != 0 }
            for i in new.indices where Int.random(in: 0..<10, using: &rng) == 0 { new[i].name += "!" }
            new.swapAt(1, new.count / 2)
            new += (0..<count / 10).map { UINode(ref: UIRef(count + 1 + $0), parent: 1, depth: 1, role: "text", name: "n",
                                                 value: nil, flags: [], key: "n") }
            let clock = ContinuousClock()
            var d = UITreeDiff(old: [], new: [])
            let elapsed = clock.measure { d = UITreeDiff(old: old, new: new) }
            return (d.operations, elapsed)
        }
        let (small, _) = ops(300)
        let (large, time) = ops(3_000)
        let ratio = Double(large) / Double(small)
        #expect(ratio > 7 && ratio < 13, "ops 300: \(small), 3000: \(large)")
        #expect(time < .seconds(1), "3,000-node diff took \(time)")
    }
}
