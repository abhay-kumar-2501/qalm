import Foundation
import Testing
@testable import QalmClaude

@MainActor @Suite struct MarkdownRenderCacheTests {
    @Test func settledInlineIsCached() {
        let cache = MarkdownRenderCache()
        let a = cache.inline("**bold** and `code`")
        #expect(cache.count == 1)
        #expect(cache.inline("**bold** and `code`") == a)
        #expect(cache.count == 1)
    }

    @Test func streamingTailIsRenderedButNotStored() {
        let cache = MarkdownRenderCache()
        // A 1,500-character paragraph streamed in 30-character flushes: one render per flush,
        // none of them kept.
        let paragraph = String(repeating: "word *em* ", count: 150)
        var prefix = ""
        for chunk in stride(from: 30, through: paragraph.count, by: 30) {
            prefix = String(paragraph.prefix(chunk))
            let streamed = cache.inline(prefix, settled: false)
            #expect(String(streamed.characters) == String(cache.inline(prefix, settled: false).characters))
        }
        #expect(cache.count == 0)
        // Once settled, the final text is stored once and matches the streamed rendering.
        let settled = cache.inline(prefix)
        #expect(cache.count == 1)
        #expect(settled == cache.inline(prefix, settled: false))
    }

    @Test func openCodeBlockIsPlainAndNotStored() {
        let cache = MarkdownRenderCache()
        let open = cache.code("let x = 1", language: "swift", tint: false)
        #expect(open == AttributedString("let x = 1"))
        #expect(cache.count == 0)
        _ = cache.code("let x = 1", language: "swift", tint: true)
        #expect(cache.count == 1)
    }

    @Test func removeAllEmptiesBothTables() {
        let cache = MarkdownRenderCache()
        _ = cache.inline("a")
        _ = cache.code("b", language: nil, tint: true)
        #expect(cache.count == 2)
        cache.removeAll()
        #expect(cache.count == 0)
    }
}
