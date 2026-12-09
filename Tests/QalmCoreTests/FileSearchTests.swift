import Foundation
import Testing
@testable import QalmCore

/// `NSPredicate(fromMetadataQueryString:)` raises an Objective-C exception on bad syntax. These
/// strings would crash the test process if `FileSearch` let the exception through.
@MainActor @Suite struct FileSearchTests {
    nonisolated static let invalid = ["", "foo", "(((", "5", "kMDItemDisplayName LIKE[cd] \"*x*\"", "\"", "&&", "||",
                          "kMDItemDisplayName == ", "$time.today(-1)", "kMDItemDisplayName == \"a\" &&"]
    nonisolated static let valid = ["kMDItemDisplayName == \"*rep*\"cd",
                        "kMDItemContentTypeTree == \"com.adobe.pdf\" && kMDItemContentModificationDate >= $time.today(-7)",
                        "(kMDItemTextContent == \"*x*\"cd || kMDItemDisplayName == \"*x*\"cd)"]

    @Test(arguments: invalid) func invalidPredicateIsNilNotACrash(_ text: String) {
        #expect(FileSearch.metadataPredicate(from: text) == nil)
        #expect(!FileSearch.isValidPredicate(text))
    }

    @Test(arguments: valid) func validPredicateParses(_ text: String) {
        #expect(FileSearch.metadataPredicate(from: text) != nil)
    }

    @Test func aHugeResultSetIsNeverWalkedPastTheLimit() {
        var asked = 0
        let hits = FileSearch.hits(resultCount: 10_000, limit: 30) { index in
            asked += 1
            return FileHit(url: URL(fileURLWithPath: "/tmp/\(index)"), displayName: "\(index)", contentType: nil, modified: nil)
        }
        #expect(hits.count == 30)
        #expect(asked == 30 * FileSearch.candidateFactor)
        #expect(FileSearch.hits(resultCount: 10_000, limit: 0) { _ in nil }.isEmpty)
    }

    @Test func theNewestWinsEvenWhenBatchesArriveOutOfDateOrder() {
        // 300 results, each older than the one before it, but the newest is the very last of the
        // candidate window (5 wanted x candidateFactor 10 = the first 50, so index 49).
        let base = Date(timeIntervalSince1970: 1_000_000)
        func date(_ index: Int) -> Date { index == 49 ? base.addingTimeInterval(9_999) : base.addingTimeInterval(Double(-index)) }
        let hits = FileSearch.hits(resultCount: 300, limit: 5) { index in
            FileHit(url: URL(fileURLWithPath: "/tmp/\(index)"), displayName: "\(index)", contentType: nil, modified: date(index))
        }
        #expect(hits.count == 5)
        #expect(hits.first?.displayName == "49")
        #expect(hits.map(\.modified) == hits.map(\.modified).sorted { ($0 ?? .distantPast) > ($1 ?? .distantPast) })
    }

    @Test func gatheringStopsOnceThereAreEnoughCandidates() {
        #expect(!FileSearch.hasEnough(resultCount: 299, limit: 30))
        #expect(FileSearch.hasEnough(resultCount: 300, limit: 30))
        #expect(FileSearch.hasEnough(resultCount: 5_000, limit: 30))
        #expect(!FileSearch.hasEnough(resultCount: 5_000, limit: 0))
    }

    @Test func searchWithBadPredicateReturnsNothing() async {
        let search = FileSearch()
        let hits = await search.search(predicate: "kMDItemDisplayName LIKE[cd] \"*x*\"", scopes: [], limit: 5)
        #expect(hits.isEmpty)
        #expect(search.runningQueryCount == 0)
    }

    @Test func liveWithBadPredicateFinishesEmpty() async {
        let search = FileSearch()
        var snapshots = 0
        for await _ in search.live(predicate: "(((", scopes: [], limit: 5) { snapshots += 1 }
        #expect(snapshots == 0)
        #expect(search.runningQueryCount == 0)
    }
}
