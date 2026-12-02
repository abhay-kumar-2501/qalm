import Foundation
import Testing
@testable import QalmCore

/// The `AXStableRefTests` cases (PR #41) that run through `TreeSession` and the fake source.
extension RefTableTests {
    func session(_ nodes: [RawUINode]) -> (TreeSession<FakeUISource>, FakeUISource) {
        let source = FakeUISource(RawTree(epoch: "e1", nodes: nodes))
        return (TreeSession(source: source), source)
    }

    @Test func refsAreNeverReused() async throws {
        let (tree, source) = session(sheet)
        _ = try await tree.read(.full)
        // "Share" is destroyed and a new element takes its place: it gets a new ref, and ref 3
        // can only fail from now on, never name the new element.
        let delete = raw("delete", "w", "button", "Delete")
        await source.load(RawTree(epoch: "e1", nodes: [window, to, delete, cancel]))
        let after = try await tree.read(.full).text
        #expect(after.contains("5 button \"Delete\"") && !after.contains("3 button"))
        await #expect(throws: UITreeError.targetChanged(3)) { try await tree.act(3, .press, binding: digest(share)) }
        await #expect(throws: UITreeError.stale(3)) { try await tree.act(3, .press, binding: nil) }
        #expect(await source.performed.isEmpty)

        // The same element whose label changes is a different control: new ref, old one retired.
        var discard = cancel
        (discard.name, discard.key) = ("Discard", "button|Discard")
        await source.load(RawTree(epoch: "e1", nodes: [window, to, delete, discard]))
        #expect(try await tree.read(.full).text.contains("6 button \"Discard\""))
        await #expect(throws: UITreeError.stale(4)) { try await tree.act(4, .press, binding: nil) }
    }

    @Test func aVerificationReadDoesNotRenumber() async throws {
        let (tree, source) = session(sheet)
        _ = try await tree.read(.full)
        // The window changes, then the engine reads it again (confirmation details, step
        // verification): the actor's refs still name the same elements.
        await source.load(RawTree(epoch: "e1", nodes: [window, to, raw("delete", "w", "button", "Delete"), share, cancel]))
        _ = try await tree.read(.full)
        _ = try await tree.act(3, .press, binding: digest(share))
        #expect(await source.performed == ["press Share"])
    }

    @Test func aChangedControlIsRefusedAtExecute() async throws {
        let (tree, source) = session(sheet)
        _ = try await tree.read(.full)
        let confirmed = try await source.facts("share").digest
        var off = share
        off.flags = ["disabled"]
        await source.load(RawTree(epoch: "e1", nodes: [window, to, off, cancel]))
        await #expect(throws: UITreeError.targetChanged(3)) { try await tree.act(3, .press, binding: confirmed) }
        await source.load(RawTree(epoch: "e1", nodes: sheet))
        _ = try await tree.act(3, .press, binding: confirmed)
        #expect(await source.performed == ["press Share"])
    }

    @Test func treeTextNestsChildrenUnderTheirParent() async throws {
        let (tree, _) = session([
            raw("doc", nil, "window", "Doc"), raw("tools", "doc", "toolbar", "Tools"),
            raw("b", "tools", "button", "Bold"), raw("i", "tools", "button", "Italic"),
            raw("body", "doc", "scrollarea", "Body"), raw("text", "body", "field", "Text"),
        ])
        let lines = try await tree.read(.full).text.split(separator: "\n").dropFirst().map(String.init)
        #expect(lines == ["1 window \"Doc\"", " 2 toolbar \"Tools\"", "  3 button \"Bold\"", "  4 button \"Italic\"",
                          " 5 scrollarea \"Body\"", "  6 field \"Text\""])
    }

    /// The window re-renders while the press is being prepared: the control the user confirmed is
    /// gone and another sits where it was.
    @Test func aConfirmedPressIsRefusedWhenItsControlIsReplaced() async throws {
        let (tree, source) = session(sheet)
        _ = try await tree.read(.full)
        await source.load(RawTree(epoch: "e1", nodes: [window, to, raw("delete", "w", "button", "Delete"), cancel]))
        await #expect(throws: UITreeError.targetChanged(3)) { try await tree.act(3, .press, binding: digest(share)) }
        #expect(await source.performed.isEmpty)
    }

    /// The control is still there but now says something else when the press would run.
    @Test func aConfirmedPressIsRefusedWhenItsControlChangesAfterTheConfirmation() async throws {
        let (tree, source) = session(sheet)
        _ = try await tree.read(.full)
        var renamed = share
        renamed.name = "Delete"
        await source.load(RawTree(epoch: "e1", nodes: [window, to, renamed, cancel]))
        await #expect(throws: UITreeError.targetChanged(3)) { try await tree.act(3, .press, binding: digest(share)) }
        #expect(await source.performed.isEmpty)
    }

    /// Controls are reordered while the press is prepared: the confirmed element is pressed,
    /// never the one that moved into its old position.
    @Test func aReorderedWindowStillPressesTheConfirmedElement() async throws {
        let (tree, source) = session(sheet)
        _ = try await tree.read(.full)
        await source.load(RawTree(epoch: "e1", nodes: [window, to, raw("delete", "w", "button", "Delete"), share, cancel]))
        _ = try await tree.act(3, .press, binding: digest(share))
        #expect(await source.performed == ["press Share"])
    }

    @Test func anActOnAReCreatedElementRebindsAndSaysSo() async throws {
        let (tree, source) = session(sheet)
        _ = try await tree.read(.full)
        await source.load(RawTree(epoch: "e1", nodes: sheet.map { n in var m = n; m.id = SourceIdentity(n.id.raw + "'"); return m }))
        let outcome = try await tree.act(3, .press, binding: digest(share))
        #expect(outcome.rebound && outcome.observation.text.contains("re-resolved by key"))
        #expect(await source.performed == ["press Share"])
    }

    /// Through the session: an old ref after a navigation can only fail.
    @Test func anOldRefFailsAfterANavigation() async throws {
        let (tree, source) = session(sheet)
        _ = try await tree.read(.full)
        await source.load(RawTree(epoch: "e2", nodes: sheet))
        _ = try await tree.read(.full)
        let error = await #expect(throws: UITreeError.self) { try await tree.act(3, .press, binding: nil) }
        guard case .pageChanged(3, _)? = error else { Issue.record("got \(String(describing: error))"); return }
        _ = try await tree.act(7, .press, binding: nil)
        #expect(await source.performed == ["press Share"])
    }
}
