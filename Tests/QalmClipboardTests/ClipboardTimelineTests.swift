import AppKit
import Foundation
import QalmCore
import Testing
@testable import QalmClipboard

// Fixtures shared by the timeline, search, undo and panel tests.

enum TimelineFixture {
    /// Tuesday 1 December 2026, 14:06, Europe/London.
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!
        c.locale = Locale(identifier: "en_GB")
        c.firstWeekday = 2
        return c
    }

    static var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 14, minute: 6))! }

    static func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    static func item(_ preview: String, date: Date, pinned: Bool = false, kind: ClipboardItem.Kind = .text,
                     flavor: ClipboardFlavor? = nil, source: String? = nil, bundle: String? = nil) -> ClipboardItem {
        ClipboardItem(id: UUID(), kind: kind, date: date, preview: preview, detail: nil, sourceName: source,
                      sourceBundleID: bundle, hash: UUID().uuidString, blob: "x.bin", plainBlob: nil, byteSize: 10,
                      isPinned: pinned, flavor: flavor)
    }
}

struct ClipboardSectionsTests {
    let cal = TimelineFixture.calendar
    let now = TimelineFixture.now

    @Test func buckets() {
        typealias F = TimelineFixture
        #expect(ClipboardSections.bucket(for: F.date(2026, 12, 1, 0, 1), now: now, calendar: cal) == .today)
        #expect(ClipboardSections.bucket(for: F.date(2026, 11, 30, 23, 59), now: now, calendar: cal) == .yesterday)
        // Monday is the first weekday: Monday 30 Nov is yesterday, so nothing else is "this week";
        // Sunday 29 Nov belongs to the previous week → its month.
        #expect(ClipboardSections.bucket(for: F.date(2026, 11, 29), now: now, calendar: cal) == .month(year: 2026, month: 11))
        #expect(ClipboardSections.bucket(for: F.date(2025, 12, 24), now: now, calendar: cal) == .month(year: 2025, month: 12))
    }

    @Test func earlierThisWeek() {
        typealias F = TimelineFixture
        let thursday = F.date(2026, 12, 3, 16)
        #expect(ClipboardSections.bucket(for: F.date(2026, 11, 30), now: thursday, calendar: cal) == .thisWeek)
        #expect(ClipboardSections.bucket(for: F.date(2026, 12, 2), now: thursday, calendar: cal) == .yesterday)
        #expect(ClipboardSections.title(for: .thisWeek, now: thursday, calendar: cal) == "Earlier this week")
    }

    @Test func sectionsInOrderWithPinnedFirst() {
        typealias F = TimelineFixture
        let rows = [
            F.item("pinned old", date: F.date(2026, 6, 1), pinned: true),
            F.item("just now", date: F.date(2026, 12, 1, 14, 2)),
            F.item("this morning", date: F.date(2026, 12, 1, 9)),
            F.item("yesterday", date: F.date(2026, 11, 30, 18)),
            F.item("november", date: F.date(2026, 11, 12)),
            F.item("last year", date: F.date(2025, 10, 3)),
        ]
        let sections = ClipboardSections.sections(for: rows, isSearching: false, now: now, calendar: cal)
        #expect(sections.map(\.title) == ["Pinned", "Today", "Yesterday", "November", "October 2025"])
        #expect(sections[1].items.map(\.preview) == ["just now", "this morning"])
        #expect(Set(sections.map(\.id)).count == sections.count)
    }

    @Test func aQueryGivesOneFlatResultsList() {
        typealias F = TimelineFixture
        let rows = [F.item("a", date: F.date(2026, 1, 1), pinned: true), F.item("b", date: now)]
        let sections = ClipboardSections.sections(for: rows, isSearching: true, now: now, calendar: cal)
        #expect(sections.count == 1)
        #expect(sections[0].title == "Results")
        #expect(sections[0].items.map(\.preview) == ["a", "b"])
        #expect(ClipboardSections.sections(for: [], isSearching: false, now: now, calendar: cal).isEmpty)
    }

    @Test func trailingTimeLabels() {
        typealias F = TimelineFixture
        let gb = Locale(identifier: "en_GB")
        #expect(ClipboardSections.timeLabel(for: F.date(2026, 12, 1, 13, 58), now: now, calendar: cal, locale: gb) == "13:58")
        #expect(ClipboardSections.timeLabel(for: F.date(2026, 11, 30, 9), now: now, calendar: cal, locale: gb) == "Mon")
        #expect(ClipboardSections.timeLabel(for: F.date(2026, 11, 12), now: now, calendar: cal, locale: gb) == "12 Nov")
        #expect(ClipboardSections.timeLabel(for: F.date(2025, 11, 12), now: now, calendar: cal, locale: gb) == "12 Nov 2025")
    }
}

@MainActor struct ClipboardSearchOperatorTests {
    typealias F = TimelineFixture

    static let items: [ClipboardItem] = [
        F.item("invoice april", date: F.now, flavor: .text, source: "Safari", bundle: "com.apple.Safari"),
        F.item("Image", date: F.now, kind: .image, flavor: .image, source: "Preview", bundle: "com.apple.Preview"),
        F.item("https://apple.com", date: F.now, flavor: .link, source: "Safari", bundle: "com.apple.Safari"),
        F.item("#559286", date: F.now, pinned: true, flavor: .color, source: "Figma"),
        F.item("func a() {}", date: F.now, flavor: .code, source: "Xcode"),
        F.item("report.pdf", date: F.now, kind: .files, source: "Finder"),
        F.item("invoice march", date: F.now, source: "Notes"),
    ]

    @Test func parseSplitsOperatorsFromWords() {
        let parsed = ClipboardSearch.parse("from:Safari invoice type:link pinned april")
        #expect(parsed.sources == ["safari"])
        #expect(parsed.flavors == [.link])
        #expect(parsed.pinnedOnly)
        #expect(parsed.text == "invoice april")
        #expect(ClipboardSearch.parse("type:nonsense hello").text == "type:nonsense hello")
        #expect(ClipboardSearch.parse("from:").text == "from:")
    }

    @Test func operatorsFilter() {
        func previews(_ q: String, _ chip: ClipboardChip = .all) -> [String] {
            ClipboardSearch.rank(Self.items, query: q, chip: chip).map(\.preview)
        }
        #expect(previews("from:safari") == ["invoice april", "https://apple.com"])
        #expect(previews("from:com.apple.preview") == ["Image"])
        #expect(previews("type:image") == ["Image"])
        #expect(previews("type:colour") == ["#559286"])
        #expect(previews("type:files") == ["report.pdf"])   // unclassified files fall back to their kind
        #expect(previews("pinned") == ["#559286"])
        #expect(previews("from:safari invoice") == ["invoice april"])
        #expect(previews("invoice") == ["invoice april", "invoice march"])
    }

    @Test func typeChipsPrefilter() {
        func previews(_ chip: ClipboardChip, _ q: String = "") -> [String] {
            ClipboardSearch.rank(Self.items, query: q, chip: chip).map(\.preview)
        }
        #expect(previews(.colors) == ["#559286"])
        #expect(previews(.links) == ["https://apple.com"])
        #expect(previews(.code) == ["func a() {}"])
        #expect(previews(.images) == ["Image"])
        #expect(previews(.files) == ["report.pdf"])
        #expect(previews(.text) == ["invoice april", "invoice march"])
        #expect(previews(.text, "march") == ["invoice march"])
        #expect(previews(.all).count == Self.items.count)
        #expect(previews(.all).first == "#559286")   // pinned first
    }

    @Test func chipsStepAndWrap() {
        #expect(ClipboardChip.all.step(1) == .text)
        #expect(ClipboardChip.all.step(-1) == .code)
        #expect(ClipboardChip.code.step(1) == .all)
        #expect(ClipboardChip.allCases.map(\.title) == ["All", "Text", "Links", "Images", "Files", "Colors", "Code"])
        #expect(ClipboardFlavor.color.title == "Color")
    }

    @Test func needleRejectsOnlyImpossibleCandidates() {
        let needle = ClipboardSearch.Needle("Inv ap")
        #expect(needle.mayMatch("invoice april"))
        #expect(!needle.mayMatch("zebra"))
        #expect(needle.mayMatch("café invoice"))   // non-ASCII candidate always goes to the matcher
        #expect(ClipboardSearch.Needle("").mayMatch("anything"))
    }

    /// The byte scorer gives exactly what `FuzzyMatcher` gives for ASCII.
    @Test func asciiScorerMatchesFuzzyMatcher() {
        let candidates = ["invoice april", "Invoice", "inv", "func snapAction(_ a: Int) -> CGRect", "https://apple.com/macos",
                          "my-file_name.txt", "camelCaseWord 2024 v2", "zebra", "a b c d e f", "Report Q3 (final).pdf",
                          "x", "receipt 42 kitchen travel", "INVOICE APRIL"]
        let queries = ["inv", "invoice", "ia", "snap", "apl", "fn", "ccw", "q3", "x", "abc", "rcpt", "INV APR", "e", "zz"]
        for query in queries {
            let needle = ClipboardSearch.Needle(query)
            for candidate in candidates {
                let expected = FuzzyMatcher.score(query: query, candidate: candidate)?.score
                let actual = needle.score(query, candidate)
                if let expected, let actual {
                    #expect(abs(expected - actual) < 1e-12, "\(query) in \(candidate)")
                } else {
                    #expect(expected == nil && actual == nil, "\(query) in \(candidate): \(String(describing: expected)) vs \(String(describing: actual))")
                }
            }
        }
    }

    /// Design spec 8: ≤ 8 ms for 600 items in release (about 0.6 ms measured there). Absolute time is
    /// flaky on a loaded Mac (79 ms against 60 ms in a full run), so this compares the CPU time of
    /// the search with a fixed byte-scanning workload over the same texts, measured in the same run on
    /// the same thread at user-interactive QoS. Core speed and load cancel out in the ratio.
    @Test func searchOf600ItemsIsFast() {
        let words = ["invoice", "meeting", "func", "report", "https://example.com/a", "colour", "budget", "notes",
                     "swift", "release", "draft", "deploy", "kitchen", "travel", "receipt"]
        var items: [ClipboardItem] = []
        for i in 0..<600 {
            let text = (0..<12).map { words[(i * 7 + $0 * 3) % words.count] }.joined(separator: " ") + " \(i)"
            items.append(F.item(String(text.prefix(200)), date: F.now, flavor: i % 5 == 0 ? .code : .text,
                                source: i % 2 == 0 ? "Safari" : "Notes"))
        }
        let texts = items.map { $0.preview }
        var sink = 0
        // Bounds are about 2.4x the ratio observed on an idle Mac: 12.9, 1.8 and 10.4.
        for (query, bound) in [("recpt", 31.0), ("type:code deploy", 4.5), ("from:safari invoice", 25.0)] {
            let ratio = CPURatio.measure({ sink &+= ClipboardSearch.rank(items, query: query, chip: .all).count },
                                         against: {
                var count = 0
                for text in texts { for byte in text.utf8 where byte == 101 || byte == 114 { count += 1 } }
                sink &+= count
            })
            print("ClipboardSearch ratio \(query): \(ratio)")
            #expect(ratio < bound, "\(query): \(ratio)x the calibration work")
        }
        #expect(sink > 0)
    }
}

/// Fastest-of-9 thread CPU time of `body` over the same for `calibration`, interleaved on this
/// thread at user-interactive QoS (restored afterwards).
///
/// The calibration is repeated within each sample until a sample lasts about as long as `body`. A
/// 60 KB byte scan alone takes tens of microseconds, so its fastest-of-9 is a single uninterrupted,
/// cache-hot, full-clock run, while the millisecond-long search is hit by clock changes and cache
/// eviction in almost every run. On a busy Mac that skewed the ratio upward (33x against 13x idle)
/// without the code being any slower. Samples of equal length have the same chance of a clean run.
private enum CPURatio {
    static func milliseconds(_ body: () -> Void) -> Double {
        func now() -> Double {
            var ts = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            return Double(ts.tv_sec) * 1000 + Double(ts.tv_nsec) / 1_000_000
        }
        let start = now()
        body()
        return now() - start
    }

    static func measure(runs: Int = 9, _ body: () -> Void, against calibration: () -> Void) -> Double {
        var previousQoS = QOS_CLASS_UNSPECIFIED
        var previousPriority: Int32 = 0
        pthread_get_qos_class_np(pthread_self(), &previousQoS, &previousPriority)
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
        defer { if previousQoS != QOS_CLASS_UNSPECIFIED { pthread_set_qos_class_self_np(previousQoS, previousPriority) } }
        body(); calibration()   // warm up
        let single = max(milliseconds(calibration), 0.000_1)
        let repeats = max(1, min(500, Int((milliseconds(body) / single).rounded())))
        func batch() { for _ in 0..<repeats { calibration() } }
        var bestBody = Double.infinity, bestBatch = Double.infinity
        for _ in 0..<runs {
            bestBody = min(bestBody, milliseconds(body))
            bestBatch = min(bestBatch, milliseconds(batch))
        }
        return bestBody / max(bestBatch / Double(repeats), 0.000_1)
    }
}
