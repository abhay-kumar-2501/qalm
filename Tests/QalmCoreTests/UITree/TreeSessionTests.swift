import Foundation
import Testing
@testable import QalmCore

/// The act pipeline and reads against the JSON-scripted fake (Fixtures/export-sheet.json):
/// window "Export" > field "To" (2), button "Share" (3), button "Cancel" (4), link "Help" (5).
@Suite struct TreeSessionTests {
    private func session() throws -> (TreeSession<FakeUISource>, FakeUISource) {
        let source = try FakeUISource(script: "export-sheet.json")
        return (TreeSession(source: source), source)
    }

    @Test func aFullReadPrintsTheTreeAtRevisionOne() async throws {
        let (tree, _) = try session()
        let obs = try await tree.read(.full)
        #expect(obs.kind == .full && obs.rev == 1 && !obs.cut)
        #expect(obs.text == """
            rev 1
            1 window "Export"
             2 field "To"
             3 button "Share"
             4 button "Cancel"
             5 link "Help" →help.example
            """)
        // Nothing changed: the next read is an empty diff at the same revision.
        let again = try await tree.read(.diff)
        #expect(again.kind == .diff && again.rev == 1 && again.text == "rev 1")
    }

    @Test func aNewDialogIsUnexpectedAndPrintedFirst() async throws {
        let (tree, source) = try session()
        _ = try await tree.read(.full)
        let outcome = try await tree.act(3, .press, binding: nil)
        #expect(outcome.effect == .unexpected && !outcome.rebound)
        #expect(outcome.observation.text == """
            rev 2 after press 3 "Share": unexpected
            ! new dialog "Shared"
            + 6 dialog "Shared"
            +  7 button "OK"
            """)
        #expect(await source.performed == ["press Share"])
        #expect(await source.settles == 1)
    }

    @Test func aTargetThatDisappearsIsGoneAndNothingIsNoChange() async throws {
        let (tree, _) = try session()
        _ = try await tree.read(.full)
        let set = try await tree.act(2, .set("ana@example.com"), binding: nil)
        #expect(set.effect == .noChange && set.readback == "ana@example.com")
        let gone = try await tree.act(4, .press, binding: nil)
        #expect(gone.effect == .gone && gone.observation.text.hasSuffix("- 4"))
    }

    @Test func aNavigationReturnsTheNewTreeAndRetiresOldRefs() async throws {
        let (tree, _) = try session()
        _ = try await tree.read(.full)
        let outcome = try await tree.act(5, .press, binding: nil)
        #expect(outcome.effect == .navigated && outcome.observation.kind == .full)
        #expect(outcome.observation.text.contains("6 window \"Help\"\n 7 text \"Welcome\""))
        // A ref from before the navigation gets the new page, never another element.
        let error = await #expect(throws: UITreeError.self) { try await tree.act(3, .press, binding: nil) }
        guard case .pageChanged(3, let page)? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(page.contains("6 window \"Help\"") && error?.localizedDescription.hasPrefix("The page changed. Here is the new page.") == true)
    }

    @Test func changesSinceARevisionAreTheVerifiersEvidence() async throws {
        let (tree, _) = try session()
        let start = try await tree.read(.full).rev
        _ = try await tree.act(3, .press, binding: nil)
        let evidence = try await tree.changes(since: start)
        #expect(evidence.kind == .diff && evidence.text.hasPrefix("rev 2 since 1") && evidence.text.contains("+ 6 dialog"))
        #expect(try await tree.changes(since: 99).kind == .full)
    }

    @Test func aKeyResolvesOnlyWhenItIsUnique() async throws {
        let (tree, source) = try session()
        #expect(try await tree.resolve(key: "button|Share") == 3)
        #expect(try await tree.resolve(key: "button|Nope") == nil)
        let twins = [raw("w", nil, "window", "Export"), raw("a", "w", "button", "Share"), raw("b", "w", "button", "Share")]
        await source.load(RawTree(epoch: "w1", nodes: twins))
        #expect(try await tree.resolve(key: "button|Share") == nil)
    }

    @Test func searchSkeletonAndCrop() async throws {
        let (tree, _) = try session()
        #expect(try await tree.read(.search("cancel")).text == "rev 1\n1 window \"Export\"\n 4 button \"Cancel\"")
        #expect(try await tree.read(.skeleton).text == "rev 1\n1 window \"Export\" (4 nodes)")
        let crop = try await tree.read(.crop(3, maxEdge: 800))
        #expect(crop.kind == .crop && crop.jpeg == Data([0xFF, 0xD8]))
        await #expect(throws: UITreeError.stale(99)) { try await tree.read(.crop(99, maxEdge: 800)) }
    }

    @Test func aFullReadOverTheCapBecomesASkeleton() async throws {
        let rows = (0..<500).map { raw("r\($0)", "l", "row", "Message number \($0) with a long subject line") }
        let source = FakeUISource(RawTree(epoch: "e", nodes: [raw("w", nil, "window", "Mail"), raw("l", "w", "list", "Inbox")] + rows))
        let obs = try await TreeSession(source: source).read(.full)
        #expect(obs.kind == .skeleton && obs.text == "rev 1\n1 window \"Mail\" (501 nodes)\n 2 list \"Inbox\" (500 nodes)")
    }

    @Test func theSessionOnlyWorksWhenCalled() async throws {
        let (tree, source) = try session()
        _ = try await tree.read(.full)
        _ = try await tree.act(2, .set("x"), binding: nil)
        // One walk per read, one per act (after settling), nothing in between.
        #expect(await source.walks == 2)
        #expect(await source.settles == 1)
    }

    /// The export sheet with Share re-created (new identity, same key), or renamed in place.
    private func sheet(share: RawUINode) throws -> RawTree {
        var tree = try #require(try JSONDecoder().decode(FakeUISource.Script.self, from: try fixture("export-sheet.json")).trees["sheet"])
        tree.nodes[2] = share
        return tree
    }

    @Test func aRebindDuringAReadIsMarkedAndReportedByTheNextAct() async throws {
        let (tree, source) = try session()
        _ = try await tree.read(.full)
        await source.load(try sheet(share: raw("share2", "w", "button", "Share")))
        let diff = try await tree.read(.diff)
        #expect(diff.rev == 2 && diff.text.contains("~ 3 button \"Share\" (re-found)"))
        let outcome = try await tree.act(3, .press, binding: nil)
        #expect(outcome.rebound)
        #expect(await source.performed == ["press Share"])
        // Reported once.
        #expect(try await tree.act(3, .press, binding: nil).rebound == false)
    }

    @Test func aControlRelabelledInPlaceIsRefusedWithoutABinding() async throws {
        let (tree, source) = try session()
        _ = try await tree.read(.full)
        await source.load(try sheet(share: raw("share", "w", "button", "Delete")))
        await #expect(throws: UITreeError.targetChanged(3)) { try await tree.act(3, .press, binding: nil) }
        #expect(await source.performed.isEmpty)
    }

    @Test func onlyAGoneTargetLeadsToReResolution() async throws {
        let (tree, source) = try session()
        _ = try await tree.read(.full)
        await source.failFacts(.actionFailed("no access"))
        await #expect(throws: UITreeError.actionFailed("no access")) { try await tree.act(3, .press, binding: nil) }
        #expect(await source.walks == 1)
    }

    /// A walk held open: the next call waits for it, so the older walk can never land last.
    @Test func callsRunOneAtATimeInArrivalOrder() async throws {
        let (tree, source) = try session()
        await source.hold()
        let first = Task { try await tree.read(.full) }
        while await source.walks < 1 { await Task.yield() }
        await source.load(named: "shared")
        let second = Task { try await tree.read(.full) }
        for _ in 0..<200 { await Task.yield() }
        #expect(await source.walks == 1)
        await source.release()
        let (a, b) = (try await first.value, try await second.value)
        #expect(a.rev == 1 && !a.text.contains("Shared"))
        #expect(b.rev == 2 && b.text.contains("6 dialog \"Shared\""))
    }

    @Test func aRepeatedIdKeepsTheFirstAndACycleIsDropped() async throws {
        let source = FakeUISource(RawTree(epoch: "e", nodes: [
            raw("w", nil, "window", "W"), raw("b", "w", "button", "First"), raw("b", "w", "button", "Second"),
            raw("x", "y", "button", "X"), raw("y", "x", "button", "Y"),
        ]))
        let text = try await TreeSession(source: source).read(.full).text
        #expect(text == "rev 1\n1 window \"W\"\n 2 button \"First\"")
    }

    /// The page navigated after the last walk: the act finds the target gone, re-walks, and must
    /// report the new page rather than a plain stale ref.
    @Test func aNavigationFoundWhileActingReturnsTheNewPage() async throws {
        let (tree, source) = try session()
        _ = try await tree.read(.full)
        await source.load(named: "help")
        let error = await #expect(throws: UITreeError.self) { try await tree.act(3, .press, binding: nil) }
        guard case .pageChanged(3, let page)? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(page.contains("6 window \"Help\""))
        #expect(await source.performed.isEmpty)
    }

    @Test func aRefusedActKeepsTheRebindPendingAndRetiredRefsDropOut() async throws {
        let (tree, source) = try session()
        _ = try await tree.read(.full)
        await source.load(try sheet(share: raw("share2", "w", "button", "Share")))
        _ = try await tree.read(.diff)
        #expect(await tree.pendingRebinds == 1)
        // Refused (binding does not match): the rebind is still reported by the next act.
        await #expect(throws: UITreeError.targetChanged(3)) { try await tree.act(3, .press, binding: "other") }
        #expect(await tree.pendingRebinds == 1)
        // The re-created element changes key: ref 3 is retired and no longer pending.
        await source.load(try sheet(share: raw("share2", "w", "button", "Delete")))
        _ = try await tree.read(.diff)
        #expect(await tree.pendingRebinds == 0)
    }
}
