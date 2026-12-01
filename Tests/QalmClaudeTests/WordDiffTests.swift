import Foundation
import Testing
@testable import QalmClaude

@Suite struct WordDiffTests {
    @Test func identical() {
        #expect(WordDiff.diff("a b c", "a b c") == [.same("a b c")])
        #expect(WordDiff.diff("a", "a") == [.same("a")])
    }

    @Test func pureInsertion() {
        #expect(WordDiff.diff("a c", "a b c") == [.same("a"), .inserted("b"), .same("c")])
        #expect(WordDiff.diff("a", "a b c") == [.same("a"), .inserted("b c")])
    }

    @Test func pureDeletion() {
        #expect(WordDiff.diff("a b c", "a c") == [.same("a"), .deleted("b"), .same("c")])
        #expect(WordDiff.diff("a b c", "c") == [.deleted("a b"), .same("c")])
    }

    @Test func replacementEmitsDeletedBeforeInserted() {
        #expect(WordDiff.diff("a b c", "a x c") == [.same("a"), .deleted("b"), .inserted("x"), .same("c")])
    }

    @Test func consecutiveTokensMerge() {
        let ops = WordDiff.diff("the quick brown fox", "the slow green fox")
        #expect(ops == [.same("the"), .deleted("quick brown"), .inserted("slow green"), .same("fox")])
    }

    @Test func usesLongestCommonSubsequence() {
        #expect(WordDiff.diff("a b c", "c a b") == [.inserted("c"), .same("a b"), .deleted("c")])
    }

    @Test func emptyCases() {
        #expect(WordDiff.diff("", "") == [])
        #expect(WordDiff.diff("", "a b") == [.inserted("a b")])
        #expect(WordDiff.diff("a b", "") == [.deleted("a b")])
        #expect(WordDiff.diff("  \n ", "") == [])
    }

    @Test func tooManyTokensReturnsNil() {
        let big = (0..<2001).map(String.init).joined(separator: " ")
        #expect(WordDiff.diff(big, "a") == nil)
        #expect(WordDiff.diff("a", big) == nil)
        #expect(WordDiff.maxTokens == 2_000)
    }

    @Test func maxTokensStillWorks() throws {
        let left = (0..<2000).map { "a\($0)" }.joined(separator: " ")
        let right = (0..<2000).map { "b\($0)" }.joined(separator: " ")
        let ops = try #require(WordDiff.diff(left, right))
        #expect(ops == [.deleted(left), .inserted(right)])
        #expect(WordDiff.diff(left, left) == [.same(left)])
    }

    @Test func whitespaceOnlyDifferencesAreSame() {
        #expect(WordDiff.diff("a b\nc", "a  b c") == [.same("a b c")])
        #expect(WordDiff.diff("a\tb\n\nc", "a b c") == [.same("a b c")])
    }
}
