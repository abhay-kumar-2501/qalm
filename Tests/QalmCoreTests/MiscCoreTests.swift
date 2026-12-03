import Foundation
import Testing
@testable import QalmCore

@MainActor @Suite struct CommandRankingTests {
    func item(_ id: String, _ score: Double, fallback: Bool = false) -> CommandItem {
        CommandItem(id: id, title: id, score: score, isFallback: fallback, action: { _ in .dismiss })
    }

    @Test func sortsByScoreThenProviderOrderWithFallbacksLast() {
        let apps = [item("apps:safari", 0.95), item("apps:mail", 0.7)]
        let calc = [item("calc:1", 1.0)]
        let claude = [item("claude:ask", 2.0, fallback: true)]
        let files = [item("files:a", 0.7), item("files:b", 0.5)]
        let merged = CommandRanking.merge([apps, calc, claude, files])
        #expect(merged.map(\.id) == ["calc:1", "apps:safari", "apps:mail", "files:a", "files:b", "claude:ask"])
    }

    @Test func capsAtNineRowsKeepingTheFallbackLast() {
        let many = (0..<20).map { item("p:\($0)", Double($0) / 20) }
        let merged = CommandRanking.merge([many, [item("f:x", 1, fallback: true)]])
        #expect(merged.count == 9)
        #expect(merged.first?.id == "p:19")
        #expect(merged.filter(\.isFallback).map(\.id) == ["f:x"])
        #expect(merged.last?.id == "f:x")
        #expect(CommandRanking.merge([many]).count == 9)
    }

    @Test func onlyTheFirstProvidersFallbackIsShown() {
        let merged = CommandRanking.merge([[item("a:1", 0.5)], [item("claude:ask", 0, fallback: true)],
                                           [item("other:ask", 5, fallback: true)]])
        #expect(merged.map(\.id) == ["a:1", "claude:ask"])
    }

    @Test func stableWithinProvider() {
        let merged = CommandRanking.merge([[item("p:b", 0.5), item("p:a", 0.5)]])
        #expect(merged.map(\.id) == ["p:b", "p:a"])
    }
}

@MainActor @Suite struct PasteboardGuardTests {
    @Test func ownWrites() {
        let guardian = PasteboardGuard()
        guardian.markOwnWrite(changeCount: 41)
        #expect(guardian.isOwnWrite(changeCount: 41))
        #expect(!guardian.isOwnWrite(changeCount: 42))
        for i in 100..<200 { guardian.markOwnWrite(changeCount: i) }
        #expect(!guardian.isOwnWrite(changeCount: 41))   // only recent writes are remembered
        #expect(guardian.isOwnWrite(changeCount: 199))
    }

    @Test func suspensionNests() {
        let guardian = PasteboardGuard()
        #expect(!guardian.isRecordingSuspended)
        let a = guardian.suspendRecording()
        var b: ObservationToken? = guardian.suspendRecording()
        #expect(guardian.isRecordingSuspended)
        a.cancel()
        #expect(guardian.isRecordingSuspended)
        b = nil
        #expect(b == nil)
        #expect(!guardian.isRecordingSuspended)
    }
}

@Suite struct ObservationTokenTests {
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    @Test func cancelRunsOnce() {
        let counter = Counter()
        let token = ObservationToken { counter.increment() }
        #expect(!token.isCancelled)
        token.cancel()
        token.cancel()
        #expect(token.isCancelled)
        #expect(counter.count == 1)
    }

    @Test func deinitCancels() {
        let counter = Counter()
        var token: ObservationToken? = ObservationToken { counter.increment() }
        #expect(token != nil)
        token = nil
        #expect(counter.count == 1)
    }
}

@Suite struct FileSearchEscapingTests {
    @Test func escapesQuotesAndWildcards() {
        #expect(FileSearch.escape(#"a"b*c\d?"#) == #"a\"b\*c\\d\?"#)
        #expect(FileSearch.escape("plain") == "plain")
    }
}

@MainActor @Suite struct IconCacheTests {
    @Test func hitReturnsTheSameImage() {
        let cache = IconCache(capacity: 4)
        let url = URL(fileURLWithPath: "/System")
        #expect(cache.cachedIcon(forFile: url) == nil)
        let a = cache.icon(forFile: url)
        #expect(cache.icon(forFile: url) === a)
        #expect(cache.cachedIcon(forFile: url) === a)
    }

    @Test func boundedByCapacity() {
        let cache = IconCache(capacity: 2)
        let urls = ["/System", "/Applications", "/Users", "/Library", "/private"].map { URL(fileURLWithPath: $0) }
        for url in urls { _ = cache.icon(forFile: url) }
        #expect(urls.filter { cache.cachedIcon(forFile: $0) != nil }.count <= 2)
    }

    @Test func removeAllEmpties() {
        let cache = IconCache()
        let url = URL(fileURLWithPath: "/System")
        _ = cache.icon(forFile: url)
        cache.removeAll()
        #expect(cache.cachedIcon(forFile: url) == nil)
    }
}

@MainActor @Suite struct ActiveTimersTests {
    @Test func countsScheduleAndInvalidateOnce() {
        let before = ActiveTimers.count
        let timer = ActiveTimers.schedule(interval: 60, tolerance: 6) {}
        #expect(ActiveTimers.count == before + 1)
        ActiveTimers.invalidate(timer)
        ActiveTimers.invalidate(timer)   // second call is a no-op
        ActiveTimers.invalidate(nil)
        #expect(ActiveTimers.count == before)
        #expect(!timer.isValid)
    }
}

@MainActor @Suite struct PermissionPollingTests {
    /// Automation checks are TCC round trips; they must not run once a second while Settings or
    /// onboarding is open.
    @Test func pollsOnlyAccessibilityAndScreenRecording() {
        #expect(PermissionCenter.polled == [.accessibility, .screenRecording])
    }
}
