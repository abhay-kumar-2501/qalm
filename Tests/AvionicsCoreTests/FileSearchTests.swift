import Foundation
import Testing
@testable import AvionicsCore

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
