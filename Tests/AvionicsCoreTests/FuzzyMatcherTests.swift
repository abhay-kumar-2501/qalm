import Testing
@testable import AvionicsCore

@Suite struct FuzzyMatcherTests {
    @Test func nonSubsequenceIsNil() {
        #expect(FuzzyMatcher.score(query: "xyz", candidate: "Safari") == nil)
        #expect(FuzzyMatcher.score(query: "safarix", candidate: "Safari") == nil)
        #expect(FuzzyMatcher.score(query: "fs", candidate: "Safari") == nil)
    }

    @Test func exactMatchScoresOne() throws {
        let r = try #require(FuzzyMatcher.score(query: "safari", candidate: "Safari"))
        #expect(r.score == 1.0)
        #expect(r.matched.count == 1)
    }

    @Test func prefixBeatsInnerMatch() throws {
        let prefix = try #require(FuzzyMatcher.score(query: "saf", candidate: "Safari"))
        let inner = try #require(FuzzyMatcher.score(query: "saf", candidate: "Microsoft Safety Center"))
        #expect(prefix.score >= 0.9)
        #expect(prefix.score < 1.0)
        #expect(prefix.score > inner.score)
    }

    @Test func safRanksSafariFirst() {
        let apps = ["Microsoft Office", "Safari", "Simple Address Finder", "Messages", "Font Book", "System Settings"]
        let ranked = apps.compactMap { name in FuzzyMatcher.score(query: "saf", candidate: name).map { (name, $0.score) } }
            .sorted { $0.1 > $1.1 }
        #expect(ranked.first?.0 == "Safari")
    }

    @Test func wordStartsBeatScatteredLetters() throws {
        let words = try #require(FuzzyMatcher.score(query: "vsc", candidate: "Visual Studio Code"))
        let scattered = try #require(FuzzyMatcher.score(query: "vsc", candidate: "Livesaucery"))
        #expect(words.score > scattered.score)
    }

    @Test func camelCaseCountsAsWordStart() throws {
        let camel = try #require(FuzzyMatcher.score(query: "fs", candidate: "FileSearch"))
        let plain = try #require(FuzzyMatcher.score(query: "fs", candidate: "Fieldsearch"))
        #expect(camel.score > plain.score)
    }

    @Test func caseAndDiacriticsIgnored() throws {
        #expect(FuzzyMatcher.score(query: "CAFE", candidate: "café menu") != nil)
        let r = try #require(FuzzyMatcher.score(query: "cafe", candidate: "Café"))
        #expect(r.score == 1.0)
    }

    @Test func matchedRangesCoverMatchedCharacters() throws {
        let candidate = "Visual Studio Code"
        let r = try #require(FuzzyMatcher.score(query: "vsc", candidate: candidate))
        let matched = r.matched.map { String(candidate[$0]) }.joined()
        #expect(matched.lowercased() == "vsc")
        let candidate2 = "Terminal"
        let r2 = try #require(FuzzyMatcher.score(query: "term", candidate: candidate2))
        #expect(r2.matched.map { String(candidate2[$0]) } == ["Term"])
    }

    @Test func consecutiveRunsMerge() throws {
        let candidate = "Activity Monitor"
        let r = try #require(FuzzyMatcher.score(query: "actmon", candidate: candidate))
        #expect(r.matched.map { String(candidate[$0]) } == ["Act", "Mon"])
    }

    @Test func scoresStayInRange() {
        let candidates = ["a", "ab", "abc def", "x y z", "ÄÖÜ", "😀 emoji app", "Calculator", "aaaaaaaaaaaaaaaa"]
        let queries = ["a", "ab", "z", "aaa", "😀", "calc", "c"]
        for c in candidates {
            for q in queries {
                if let r = FuzzyMatcher.score(query: q, candidate: c) {
                    #expect(r.score >= 0 && r.score <= 1, "\(q) in \(c) gave \(r.score)")
                }
            }
        }
    }

    @Test func emptyQueryMatchesWithZero() throws {
        let r = try #require(FuzzyMatcher.score(query: "", candidate: "Safari"))
        #expect(r.score == 0)
        #expect(r.matched.isEmpty)
    }

    @Test func queryWhitespaceIgnored() {
        #expect(FuzzyMatcher.score(query: "vis code", candidate: "Visual Studio Code") != nil)
    }
}
