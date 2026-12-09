import CoreGraphics
import Foundation
import QalmCore
import Testing
@testable import QalmAutopilot

/// Phase 0 of the UI-tree design: refs are stable and never reused, internal reads do not
/// renumber them, and a confirmed AX action runs on the element the user saw or not at all.
@Suite(.timeLimit(.minutes(5))) struct AXStableRefTests {
    private let preview = "com.apple.Preview"

    /// window "Export" > [field "To", button "Share", button "Cancel"]: refs 1, 2, 3, 4.
    private func exportSheet() -> (window: FakeElement, to: FakeElement, share: FakeElement, cancel: FakeElement) {
        let to = FakeElement("AXTextField", "To")
        let share = FakeElement("AXButton", "Share")
        let cancel = FakeElement("AXButton", "Cancel")
        return (FakeElement("AXWindow", "Export", children: [to, share, cancel]), to, share, cancel)
    }

    private func refs(_ snap: AXSnapshot) -> [String: Int] {
        Dictionary(snap.nodes.map { ($0.label, $0.id) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Refs

    @Test func refsAreStableAcrossWalks() async throws {
        let ax = FakeTreeAX()
        let sheet = exportSheet()
        ax.add(app: preview, window: sheet.window)
        let first = refs(try await ax.snapshot(app: preview, window: nil))
        #expect(first == ["Export": 1, "To": 2, "Share": 3, "Cancel": 4])

        // A new control appears before the others: nothing already seen is renumbered.
        let help = FakeElement("AXButton", "Help")
        sheet.window.children.insert(help, at: 0)
        let second = refs(try await ax.snapshot(app: preview, window: nil))
        #expect(second == ["Export": 1, "Help": 5, "To": 2, "Share": 3, "Cancel": 4])

        // The same element whose value changes keeps its ref.
        sheet.to.attributes.value = "ana@example.com"
        #expect(refs(try await ax.snapshot(app: preview, window: nil)) == second)
    }

    @Test func refsAreNeverReused() async throws {
        let ax = FakeTreeAX()
        let sheet = exportSheet()
        ax.add(app: preview, window: sheet.window)
        _ = try await ax.snapshot(app: preview, window: nil)

        // "Share" is destroyed and a new element takes its place: it gets a new ref, and ref 3
        // can only fail from now on, never name the new element.
        let delete = FakeElement("AXButton", "Delete")
        sheet.window.replace(sheet.share, with: delete)
        let after = refs(try await ax.snapshot(app: preview, window: nil))
        #expect(after["Delete"] == 5)
        #expect(!after.values.contains(3))
        await #expect(throws: AXDriverError.targetChanged(3)) {
            try await ax.press(app: preview, node: 3, expecting: AXControlFingerprint(role: "AXButton", label: "Share", enabled: true))
        }
        await #expect(throws: AXDriverError.self) { try await ax.press(app: preview, node: 3) }
        #expect(ax.presses.isEmpty)

        // The same element whose label changes is a different control: new ref, old one retired.
        sheet.cancel.label = "Discard"
        let renamed = refs(try await ax.snapshot(app: preview, window: nil))
        #expect(renamed["Discard"] == 6)
        await #expect(throws: AXDriverError.staleNode(4)) { try await ax.details(app: preview, node: 4) }
    }

    @Test func aRefSessionNeverHandsOutAnOldRef() {
        var session = AXRefSession<FakeElement>()
        let source = FakeElementSource()
        var seen = Set<Int>()
        for i in 0..<50 {
            let element = FakeElement("AXButton", "B\(i % 3)")
            let ref = session.ref(for: element, attributes: element.attributes, path: ["AXWindow"], source: source)
            #expect(seen.insert(ref).inserted)
            if i.isMultiple(of: 2) { session.retire(ref) }
        }
        #expect(session.nextRef == 51)
    }

    @Test func aVerificationSnapshotDoesNotRenumber() async throws {
        let ax = FakeTreeAX()
        let sheet = exportSheet()
        ax.add(app: preview, window: sheet.window)
        let actor = refs(try await ax.snapshot(app: preview, window: nil))
        // The window changes, then the engine reads it again (confirmation details, step
        // verification): the actor's refs still name the same elements.
        sheet.window.children.insert(FakeElement("AXButton", "Delete"), at: 1)
        _ = try await ax.snapshot(app: preview, window: nil)
        try await ax.press(app: preview, node: try #require(actor["Share"]),
                           expecting: AXControlFingerprint(role: "AXButton", label: "Share", enabled: true))
        #expect(ax.presses == ["Share"])
    }

    @Test func aChangedControlIsRefusedAtExecute() async throws {
        let ax = FakeTreeAX()
        let sheet = exportSheet()
        ax.add(app: preview, window: sheet.window)
        _ = try await ax.snapshot(app: preview, window: nil)
        let confirmed = try await ax.details(app: preview, node: 3).control
        sheet.share.attributes.enabled = false
        await #expect(throws: AXDriverError.targetChanged(3)) { try await ax.press(app: preview, node: 3, expecting: confirmed) }
        sheet.share.attributes.enabled = true
        try await ax.press(app: preview, node: 3, expecting: confirmed)
        #expect(ax.presses == ["Share"])
    }

    @Test func snapshotTextNestsChildrenUnderTheirParent() async throws {
        let ax = FakeTreeAX()
        let window = FakeElement("AXWindow", "Doc", children: [
            FakeElement("AXToolbar", "Tools", children: [FakeElement("AXButton", "Bold"), FakeElement("AXButton", "Italic")]),
            FakeElement("AXScrollArea", "Body", children: [FakeElement("AXTextArea", "Text")]),
        ])
        ax.add(app: preview, window: window)
        let snap = try await ax.snapshot(app: preview, window: nil)
        #expect(snap.nodes.map(\.label) == ["Doc", "Tools", "Bold", "Italic", "Body", "Text"])
        #expect(snap.nodes.map(\.depth) == [0, 1, 2, 2, 1, 2])
        let lines = snap.text.split(separator: "\n").dropFirst().map(String.init)
        #expect(lines.count == 6)
        #expect(lines[1].hasPrefix(" [2] AXToolbar \"Tools\""))
        #expect(lines[2].hasPrefix("  [3] AXButton \"Bold\""))
        #expect(lines[4].hasPrefix(" [5] AXScrollArea \"Body\""))
        #expect(lines[5].hasPrefix("  [6] AXTextArea \"Text\""))
    }

    @Test func aDepthFirstWalkKeepsParentsWithTheirChildrenWhenTruncated() throws {
        var session = AXRefSession<FakeElement>()
        let rows = (0..<(AXSnapshot.maxNodes + 50)).map { FakeElement("AXRow", "Row \($0)") }
        let window = FakeElement("AXWindow", "Big", children: [FakeElement("AXTable", "Table", children: rows),
                                                               FakeElement("AXButton", "Done")])
        let (nodes, truncated) = try session.walk(root: window, source: FakeElementSource(), defaultButton: nil)
        #expect(truncated)
        #expect(nodes.count <= AXSnapshot.maxNodes)
        #expect(nodes.prefix(3).map(\.label) == ["Big", "Table", "Row 0"])
    }

    // MARK: Confirmed presses through the engine

    /// The tool results the actor was given, as the audit log recorded them.
    @MainActor private func allResults(_ h: Harness, _ id: TaskID) -> [String] {
        h.log(id).filter { $0["type"]?.stringValue == "tool_result" }
            .map { record in ["error", "output", "content"].compactMap { record[$0]?.stringValue }.joined(separator: " ") }
    }

    /// The window re-renders while the press is being prepared (the confirmation reads the
    /// window again): the control the user confirmed is gone and another sits where it was.
    @Test @MainActor func aConfirmedPressIsRefusedWhenItsControlIsReplaced() async {
        let ax = FakeTreeAX()
        let sheet = exportSheet()
        ax.add(app: preview, window: sheet.window)
        let delete = FakeElement("AXButton", "Delete")
        ax.beforeSnapshot(2) { sheet.window.replace(sheet.share, with: delete) }
        let h = Harness(model: TestModel([Turns.plan(apps: [preview], effects: [.outward], tiers: [2]),
                                          Turns.call("ax_snapshot", ["app": .string(preview), "window": .null]),
                                          Turns.call("ax_press", ["app": .string(preview), "node": 3]), Turns.finish()]),
                        axDriver: ax)
        let id = await h.startApproved()
        await h.until("confirm") { h.state(id) == .awaitingUser(.confirmation) }
        #expect(h.snapshot(id)?.pending?.details.contains("Press: Share") == true)
        h.engine.answer(.approve, for: id)
        await h.until("done") { h.state(id)?.isFinished == true }
        #expect(ax.presses.isEmpty, "pressed \(ax.presses) instead of refusing")
        let results = allResults(h, id)
        #expect(results.contains { $0.contains("The control changed after you confirmed; nothing was pressed") }, "\(results)")
        #expect(FailureClassifier.classify(toolError: "The control changed after you confirmed; nothing was pressed.") == .groundingMiss)
    }

    /// The control is still there but now says something else when the press would run.
    @Test @MainActor func aConfirmedPressIsRefusedWhenItsControlChangesAfterTheConfirmation() async {
        let ax = FakeTreeAX()
        let sheet = exportSheet()
        ax.add(app: preview, window: sheet.window)
        let h = Harness(model: TestModel([Turns.plan(apps: [preview], effects: [.outward], tiers: [2]),
                                          Turns.call("ax_snapshot", ["app": .string(preview), "window": .null]),
                                          Turns.call("ax_press", ["app": .string(preview), "node": 3]), Turns.finish()]),
                        axDriver: ax)
        let id = await h.startApproved()
        await h.until("confirm") { h.state(id) == .awaitingUser(.confirmation) }
        sheet.share.label = "Delete"
        h.engine.answer(.approve, for: id)
        await h.until("done") { h.state(id)?.isFinished == true }
        #expect(ax.presses.isEmpty, "pressed \(ax.presses) instead of refusing")
        let results = allResults(h, id)
        #expect(results.contains { $0.contains("The control changed after you confirmed; nothing was pressed") }, "\(results)")
    }

    /// Controls are reordered while the press is prepared: the confirmed element is pressed,
    /// never the one that moved into its old position.
    @Test @MainActor func aReorderedWindowStillPressesTheConfirmedElement() async {
        let ax = FakeTreeAX()
        let sheet = exportSheet()
        ax.add(app: preview, window: sheet.window)
        let delete = FakeElement("AXButton", "Delete")
        ax.beforeSnapshot(2) { sheet.window.children = [sheet.to, delete, sheet.share, sheet.cancel] }
        let h = Harness(model: TestModel([Turns.plan(apps: [preview], effects: [.outward], tiers: [2]),
                                          Turns.call("ax_snapshot", ["app": .string(preview), "window": .null]),
                                          Turns.call("ax_press", ["app": .string(preview), "node": 3]), Turns.finish()]),
                        axDriver: ax)
        let id = await h.startApproved()
        await h.until("confirm") { h.state(id) == .awaitingUser(.confirmation) }
        h.engine.answer(.approve, for: id)
        await h.until("done") { h.state(id)?.isFinished == true }
        #expect(ax.presses == ["Share"])
    }
}
