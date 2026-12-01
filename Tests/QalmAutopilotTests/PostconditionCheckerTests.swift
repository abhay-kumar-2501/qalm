import CryptoKit
import Foundation
import QalmCore
import Synchronization
import Testing
@testable import QalmAutopilot

/// Counts evaluations and answers a fixed result for its kinds.
private final class SpyEvaluator: PostconditionEvaluating {
    let kinds: Set<String>
    private let result: PostconditionResult
    private let seen = Mutex<[Postcondition]>([])

    init(kinds: Set<String>, result: PostconditionResult) {
        self.kinds = kinds
        self.result = result
    }

    var calls: [Postcondition] { seen.withLock { $0 } }

    func evaluate(_ condition: Postcondition) async -> PostconditionResult {
        seen.withLock { $0.append(condition) }
        return result
    }
}

private func sha256(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

private let eventCondition = Postcondition.eventExists(identifier: "E1", title: nil, start: nil)

/// `PostconditionChecker`: what the engine reads itself, without a model (PRD 4.3, 6.1).
@Suite struct PostconditionCheckerTests {
    private func checker(evaluators: [any PostconditionEvaluating] = [], ax: (any AXDriving)? = nil,
                         blackboard: [String: JSON] = [:]) -> PostconditionChecker {
        PostconditionChecker(evaluators: evaluators, ax: ax, blackboard: blackboard)
    }

    // MARK: Files

    @Test func fileExistsHoldsForAnExistingFile() async {
        let dir = TempDir()
        let file = dir.file("a.txt", "hello")
        let result = await checker().evaluate(.fileExists(path: file.path, minSize: nil, sha256: nil))
        guard case .holds(let why) = result else { Issue.record("\(result)"); return }
        #expect(why.hasSuffix("exists"))
    }

    @Test func fileExistsFailsForAMissingFile() async {
        let dir = TempDir()
        let result = await checker().evaluate(.fileExists(path: dir.url.appendingPathComponent("nope.txt").path, minSize: nil, sha256: nil))
        guard case .fails(let why) = result else { Issue.record("\(result)"); return }
        #expect(why.hasPrefix("missing:"))
    }

    @Test func fileExistsChecksTheMinimumSize() async {
        let dir = TempDir()
        let file = dir.file("five.txt", "12345")
        let big = await checker().evaluate(.fileExists(path: file.path, minSize: 6, sha256: nil))
        guard case .fails(let why) = big else { Issue.record("\(big)"); return }
        #expect(why.contains("5 bytes") && why.contains("at least 6"))
        if case .holds = await checker().evaluate(.fileExists(path: file.path, minSize: 5, sha256: nil)) {} else { Issue.record("5 bytes should satisfy minSize 5") }
        if case .holds = await checker().evaluate(.fileExists(path: file.path, minSize: 1, sha256: nil)) {} else { Issue.record("minSize 1") }
    }

    @Test func fileExistsChecksTheDigest() async {
        let dir = TempDir()
        let file = dir.file("d.txt", "digest me")
        if case .holds = await checker().evaluate(.fileExists(path: file.path, minSize: nil, sha256: sha256("digest me"))) {}
        else { Issue.record("matching digest should hold") }
        // The expected digest may be written in upper case.
        if case .holds = await checker().evaluate(.fileExists(path: file.path, minSize: nil, sha256: sha256("digest me").uppercased())) {}
        else { Issue.record("upper-case digest should hold") }
        let wrong = await checker().evaluate(.fileExists(path: file.path, minSize: nil, sha256: sha256("something else")))
        guard case .fails(let why) = wrong else { Issue.record("\(wrong)"); return }
        #expect(why.contains("different content"))
    }

    @Test func aFolderCannotBeDigestedSoItIsUnknownNotFailed() async {
        let dir = TempDir()
        let folder = dir.folder("sub")
        let result = await checker().evaluate(.fileExists(path: folder.path, minSize: nil, sha256: sha256("x")))
        guard case .unknown = result else { Issue.record("\(result)"); return }
    }

    @Test func fileExistsUnderBothSizeAndDigestNeedsBoth() async {
        let dir = TempDir()
        let file = dir.file("both.txt", "abc")
        let tooBig = await checker().evaluate(.fileExists(path: file.path, minSize: 10, sha256: sha256("abc")))
        guard case .fails = tooBig else { Issue.record("\(tooBig)"); return }
        let wrongHash = await checker().evaluate(.fileExists(path: file.path, minSize: 1, sha256: sha256("abd")))
        guard case .fails = wrongHash else { Issue.record("\(wrongHash)"); return }
        let fine = await checker().evaluate(.fileExists(path: file.path, minSize: 3, sha256: sha256("abc")))
        guard case .holds = fine else { Issue.record("\(fine)"); return }
    }

    @Test func pathsMayBeFileURLsAndTildePaths() async {
        let dir = TempDir()
        let file = dir.file("with space.txt", "x")
        if case .holds = await checker().evaluate(.fileExists(path: file.absoluteString, minSize: nil, sha256: nil)) {}
        else { Issue.record("file:// URL should resolve") }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let tilde = await checker().evaluate(.fileAbsent(path: "~/qalm-nothing-here-\(UUID().uuidString)"))
        guard case .holds(let why) = tilde else { Issue.record("\(tilde)"); return }
        #expect(why.hasPrefix("~/") && !why.contains(home))
        #expect(PostconditionChecker.path("~/x") == home + "/x")
        #expect(PostconditionChecker.path("file:///tmp/a%20b") == "/tmp/a b")
        #expect(PostconditionChecker.path("/plain/path") == "/plain/path")
    }

    @Test func fileAbsent() async {
        let dir = TempDir()
        let file = dir.file("gone.txt")
        let there = await checker().evaluate(.fileAbsent(path: file.path))
        guard case .fails(let why) = there else { Issue.record("\(there)"); return }
        #expect(why.contains("still there"))
        try? FileManager.default.removeItem(at: file)
        let gone = await checker().evaluate(.fileAbsent(path: file.path))
        guard case .holds(let why2) = gone else { Issue.record("\(gone)"); return }
        #expect(why2.contains("gone"))
    }

    @Test func folderContainsCountsVisibleItemsOnly() async {
        let dir = TempDir()
        let folder = dir.folder("f")
        dir.file("f/a.txt")
        dir.file("f/b.txt")
        dir.file("f/.hidden")
        let two = await checker().evaluate(.folderContains(path: folder.path, count: 2))
        guard case .holds(let why) = two else { Issue.record("\(two)"); return }
        #expect(why.contains("2 items"))
        let three = await checker().evaluate(.folderContains(path: folder.path, count: 3))
        guard case .fails(let why3) = three else { Issue.record("\(three)"); return }
        #expect(why3.contains("2 items") && why3.contains("expected 3"))
        let zero = await checker().evaluate(.folderContains(path: folder.path, count: 0))
        guard case .holds = zero else { Issue.record("\(zero)"); return }
    }

    @Test func folderContainsOnAMissingFolderOrAFileFails() async {
        let dir = TempDir()
        let file = dir.file("plain.txt")
        for path in [dir.url.appendingPathComponent("nope").path, file.path] {
            let result = await checker().evaluate(.folderContains(path: path, count: 0))
            guard case .fails(let why) = result else { Issue.record("\(result)"); continue }
            #expect(why.contains("not a readable folder"))
        }
    }

    // MARK: Accessibility

    @Test func axValueHoldsWhenTheFieldHoldsTheText() async {
        let ax = FakeAX()
        ax.add(app: "com.apple.TextEdit", nodes: [AXNode(id: 3, role: "AXTextField", label: "Name", value: "hello")])
        let c = checker(ax: ax)
        for selector in ["node:3", "3"] {
            let result = await c.evaluate(.axValue(app: "com.apple.TextEdit", selector: selector, equals: "hello"))
            guard case .holds = result else { Issue.record("\(selector): \(result)"); continue }
        }
    }

    @Test func axValueFailsWhenTheTextDiffers() async {
        let ax = FakeAX()
        ax.add(app: "com.apple.TextEdit", nodes: [AXNode(id: 3, role: "AXTextField", value: "hello"),
                                                 AXNode(id: 4, role: "AXTextField", value: nil)])
        let c = checker(ax: ax)
        let different = await c.evaluate(.axValue(app: "com.apple.TextEdit", selector: "node:3", equals: "goodbye"))
        guard case .fails(let why) = different else { Issue.record("\(different)"); return }
        #expect(why.contains("different text"))
        // An empty field reads as "".
        let empty = await c.evaluate(.axValue(app: "com.apple.TextEdit", selector: "node:4", equals: "hello"))
        guard case .fails = empty else { Issue.record("\(empty)"); return }
        let emptyHolds = await c.evaluate(.axValue(app: "com.apple.TextEdit", selector: "node:4", equals: ""))
        guard case .holds = emptyHolds else { Issue.record("\(emptyHolds)"); return }
    }

    @Test func axValueComparesWhatASnapshotCanHoldForLongText() async {
        let long = String(repeating: "abcdefghij", count: 25) // 250 characters
        let ax = FakeAX()
        ax.add(app: "app", nodes: [AXNode(id: 1, role: "AXTextArea", value: String(long.prefix(AXSnapshot.maxValueCharacters)))])
        let c = checker(ax: ax)
        let result = await c.evaluate(.axValue(app: "app", selector: "node:1", equals: long))
        guard case .holds = result else { Issue.record("\(result)"); return }
        let wrong = await c.evaluate(.axValue(app: "app", selector: "node:1", equals: "z" + long.dropFirst()))
        guard case .fails = wrong else { Issue.record("\(wrong)"); return }
    }

    @Test func axValueIsUnknownForASecureFieldAndNeverReadsIt() async {
        let ax = FakeAX()
        ax.add(app: "app", nodes: [AXNode(id: 1, role: "AXTextField", subrole: "AXSecureTextField", value: "hunter2", isSecure: true)])
        let result = await checker(ax: ax).evaluate(.axValue(app: "app", selector: "node:1", equals: "hunter2"))
        guard case .unknown(let why) = result else { Issue.record("\(result)"); return }
        #expect(why.contains("secure"))
        #expect(!why.contains("hunter2"))
    }

    @Test func axValueIsUnknownWithoutADriverAForeignSelectorAStaleNodeOrANotRunningApp() async {
        let ax = FakeAX()
        ax.add(app: "app", nodes: [AXNode(id: 1, role: "AXTextField", value: "x")])
        let noAX = await checker(ax: nil).evaluate(.axValue(app: "app", selector: "node:1", equals: "x"))
        let badSelector = await checker(ax: ax).evaluate(.axValue(app: "app", selector: "#title", equals: "x"))
        let stale = await checker(ax: ax).evaluate(.axValue(app: "app", selector: "node:99", equals: "x"))
        let notRunning = await checker(ax: ax).evaluate(.axValue(app: "other", selector: "node:1", equals: "x"))
        for result in [noAX, badSelector, stale, notRunning] {
            guard case .unknown = result else { Issue.record("\(result)"); continue }
        }
    }

    @Test func axExists() async {
        let ax = FakeAX()
        ax.add(app: "app", nodes: [AXNode(id: 2, role: "AXButton", label: "Save")])
        let c = checker(ax: ax)
        let there = await c.evaluate(.axExists(app: "app", selector: "node:2"))
        guard case .holds = there else { Issue.record("\(there)"); return }
        let gone = await c.evaluate(.axExists(app: "app", selector: "node:9"))
        guard case .fails(let why) = gone else { Issue.record("\(gone)"); return }
        #expect(why.contains("gone"))
        let noAX = await checker().evaluate(.axExists(app: "app", selector: "node:2"))
        guard case .unknown = noAX else { Issue.record("\(noAX)"); return }
        let badSelector = await c.evaluate(.axExists(app: "app", selector: "title"))
        guard case .unknown = badSelector else { Issue.record("\(badSelector)"); return }
    }

    @Test func nodeSelectorParsing() {
        #expect(PostconditionChecker.node("node:12") == 12)
        #expect(PostconditionChecker.node("12") == 12)
        #expect(PostconditionChecker.node("node:") == nil)
        #expect(PostconditionChecker.node("node:x") == nil)
        #expect(PostconditionChecker.node("#id") == nil)
    }

    // MARK: Blackboard

    @Test func blackboardHas() async {
        let c = checker(blackboard: ["total": 3])
        let there = await c.evaluate(.blackboardHas(key: "total"))
        guard case .holds = there else { Issue.record("\(there)"); return }
        let missing = await c.evaluate(.blackboardHas(key: "other"))
        guard case .unknown(let why) = missing else { Issue.record("\(missing)"); return }
        #expect(why.contains("other"))
    }

    // MARK: Combinators

    @Test func allHoldsOnlyWhenEveryPartHolds() async {
        let dir = TempDir()
        let a = dir.file("a"), b = dir.file("b")
        let result = await checker().evaluate(.all([.fileExists(path: a.path, minSize: nil, sha256: nil),
                                                    .fileExists(path: b.path, minSize: nil, sha256: nil)]))
        guard case .holds(let why) = result else { Issue.record("\(result)"); return }
        #expect(why.contains("; "))
        let many = await checker().evaluate(.all([Postcondition](repeating: .fileExists(path: a.path, minSize: nil, sha256: nil), count: 4)))
        #expect(many == .holds("all 4 checks hold"))
        #expect(await checker().evaluate(.all([])) == .holds(""))
    }

    @Test func allShortCircuitsOnAFailure() async {
        let dir = TempDir()
        let spy = SpyEvaluator(kinds: ["eventExists"], result: .holds("x"))
        let result = await checker(evaluators: [spy]).evaluate(.all([.fileExists(path: dir.url.appendingPathComponent("no").path, minSize: nil, sha256: nil),
                                                                    eventCondition]))
        guard case .fails = result else { Issue.record("\(result)"); return }
        #expect(spy.calls.isEmpty)
    }

    @Test func allPropagatesUnknownButAFailureStillWins() async {
        let dir = TempDir()
        let present = dir.file("p")
        let missing = dir.url.appendingPathComponent("m").path
        let unknown = Postcondition.judged(rubric: "r")
        let holds = Postcondition.fileExists(path: present.path, minSize: nil, sha256: nil)
        let fails = Postcondition.fileExists(path: missing, minSize: nil, sha256: nil)
        let c = checker()
        guard case .unknown = await c.evaluate(.all([holds, unknown])) else { Issue.record("holds+unknown"); return }
        guard case .unknown = await c.evaluate(.all([unknown, holds])) else { Issue.record("unknown+holds"); return }
        guard case .fails = await c.evaluate(.all([unknown, fails])) else { Issue.record("unknown+fails"); return }
        guard case .fails = await c.evaluate(.all([holds, unknown, fails])) else { Issue.record("holds+unknown+fails"); return }
    }

    @Test func anyHoldsAtTheFirstHoldingPartAndSkipsTheRest() async {
        let dir = TempDir()
        let present = dir.file("p")
        let spy = SpyEvaluator(kinds: ["eventExists"], result: .holds("x"))
        let result = await checker(evaluators: [spy]).evaluate(.any([.fileExists(path: dir.url.appendingPathComponent("no").path, minSize: nil, sha256: nil),
                                                                    .fileExists(path: present.path, minSize: nil, sha256: nil),
                                                                    eventCondition]))
        guard case .holds = result else { Issue.record("\(result)"); return }
        #expect(spy.calls.isEmpty)
    }

    @Test func anyFailsOnlyWhenEveryPartFailsAndUnknownBlocksThat() async {
        let dir = TempDir()
        let missing1 = Postcondition.fileAbsent(path: dir.file("x").path)
        let missing2 = Postcondition.fileExists(path: dir.url.appendingPathComponent("y").path, minSize: nil, sha256: nil)
        let c = checker()
        let both = await c.evaluate(.any([missing1, missing2]))
        guard case .fails(let why) = both else { Issue.record("\(both)"); return }
        #expect(why.contains("still there"))
        guard case .unknown = await c.evaluate(.any([missing1, .judged(rubric: "r")])) else { Issue.record("fails+unknown"); return }
        guard case .unknown = await c.evaluate(.any([.judged(rubric: "r"), missing1])) else { Issue.record("unknown+fails"); return }
        #expect(await c.evaluate(.any([])) == .fails("no alternative holds"))
    }

    @Test func nestedCombinators() async {
        let dir = TempDir()
        let present = dir.file("p")
        let missing = dir.url.appendingPathComponent("m").path
        let tree = Postcondition.all([.any([.fileExists(path: missing, minSize: nil, sha256: nil),
                                            .fileExists(path: present.path, minSize: nil, sha256: nil)]),
                                      .fileAbsent(path: missing)])
        guard case .holds = await checker().evaluate(tree) else { Issue.record("nested should hold"); return }
    }

    // MARK: Judged, evaluators and unknown kinds

    @Test func judgedIsUnknownSoTheVerifierDecides() async {
        let result = await checker().evaluate(.judged(rubric: "the email reads politely"))
        #expect(result == .unknown("judged by the verifier"))
    }

    @Test func anUnregisteredKindIsUnknown() async {
        for condition in [eventCondition, .reminderExists(identifier: "R", title: nil), .noteContains(identifier: "N", text: "t"),
                          .mailDraftExists(recipients: [], subjectContains: "s", bodyHash: nil), .mailInSent(messageID: "M"),
                          .domExists(selector: "#a", text: nil), .urlMatches(pattern: "x"), .verbResult(verb: "v")] {
            let result = await checker().evaluate(condition)
            #expect(result == .unknown("no evaluator for \(condition.kind)"))
        }
    }

    @Test func aRegisteredEvaluatorAnswersForItsKindOnly() async {
        let spy = SpyEvaluator(kinds: ["eventExists", "reminderExists"], result: .holds("in Calendar"))
        let c = checker(evaluators: [spy])
        #expect(await c.evaluate(eventCondition) == .holds("in Calendar"))
        #expect(await c.evaluate(.reminderExists(identifier: "R", title: nil)) == .holds("in Calendar"))
        #expect(await c.evaluate(.mailInSent(messageID: "M")) == .unknown("no evaluator for mailInSent"))
        #expect(spy.calls == [eventCondition, .reminderExists(identifier: "R", title: nil)])
    }

    @Test func theFirstEvaluatorWithTheKindIsUsedAndAnUnknownAnswerStaysUnknown() async {
        let first = SpyEvaluator(kinds: ["eventExists"], result: .unknown("cannot read"))
        let second = SpyEvaluator(kinds: ["eventExists"], result: .holds("x"))
        let result = await checker(evaluators: [first, second]).evaluate(eventCondition)
        #expect(result == .unknown("cannot read"))
        #expect(second.calls.isEmpty)
    }

    @Test func evaluatorsAreReachedInsideCombinators() async {
        let spy = SpyEvaluator(kinds: ["eventExists"], result: .fails("no such event"))
        let result = await checker(evaluators: [spy]).evaluate(.all([.blackboardHas(key: "k"), eventCondition]))
        // The blackboard key is unknown (empty board) and the event fails: a failure wins.
        #expect(result == .fails("no such event"))
        #expect(spy.calls.count == 1)
    }

    // MARK: resultPaths

    @Test func resultPathsBuildsAFileExistsCheckFromPathLinks() {
        #expect(PostconditionChecker.resultPaths([]) == nil)
        #expect(PostconditionChecker.resultPaths(["https://example.com/a", "mailto:a@b.co", "E1"]) == nil)
        #expect(PostconditionChecker.resultPaths(["/tmp/a.txt"]) == .fileExists(path: "/tmp/a.txt", minSize: nil, sha256: nil))
        #expect(PostconditionChecker.resultPaths(["~/Desktop/a.zip", "https://x.y/z", "file:///tmp/b.txt"])
            == .all([.fileExists(path: "~/Desktop/a.zip", minSize: nil, sha256: nil),
                     .fileExists(path: "file:///tmp/b.txt", minSize: nil, sha256: nil)]))
    }

    @Test func resultPathsFeedTheCheckerEndToEnd() async {
        let dir = TempDir()
        let there = dir.file("made.txt")
        let gone = dir.url.appendingPathComponent("gone.txt")
        let holds = PostconditionChecker.resultPaths([there.path])
        let fails = PostconditionChecker.resultPaths([there.path, gone.path])
        guard let holds, let fails else { Issue.record("no condition"); return }
        guard case .holds = await checker().evaluate(holds) else { Issue.record("should hold"); return }
        guard case .fails = await checker().evaluate(fails) else { Issue.record("should fail"); return }
    }
}
