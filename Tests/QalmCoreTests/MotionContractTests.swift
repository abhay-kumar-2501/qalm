import Foundation
import Testing

/// UI-PRD 8.1 B3 and B4: source scans over all of `Sources/` (comment lines ignored).
///
/// B3 `noEndlessAnimationAnywhere` (replaces `noRepeatForeverAnywhere`): no endless animation,
/// no indeterminate spinner, no symbol effect that is not value-triggered. Known uses in files
/// this branch does not rewrite yet are listed, with an occurrence count, in
/// `EndlessAnimationAllowList.txt`; the list only shrinks.
///
/// B4 `timelineAllowList`: every `TimelineView(` is `.periodic` at 1 s or slower or
/// `.everyMinute`, and is listed in `TimelineAllowList.txt`.
///
/// Calls are matched as whole statements: a line whose parentheses are still open is joined
/// with the following lines, so a call split over several lines is checked as one.
@Suite struct MotionContractTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    static let testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

    struct Statement {
        let path: String      // relative to the package root
        let number: Int       // first line
        let text: String      // trimmed lines joined with single spaces
    }

    /// Joins the non-comment lines of `text` into statements (open parentheses continue a line).
    static func statements(in text: String, path: String) -> [Statement] {
        var out: [Statement] = []
        var buffer: [String] = []
        var start = 0
        var depth = 0
        for (i, raw) in text.components(separatedBy: "\n").enumerated() {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("//") || t.hasPrefix("*") || t.hasPrefix("/*") { continue }
            if buffer.isEmpty { start = i + 1 }
            buffer.append(t)
            for ch in t {
                if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 }
            }
            // Close the statement when balanced (or give up after 40 lines: unbalanced strings).
            if depth <= 0 || buffer.count >= 40 {
                out.append(Statement(path: path, number: start, text: buffer.joined(separator: " ")))
                buffer = []
                depth = 0
            }
        }
        if !buffer.isEmpty { out.append(Statement(path: path, number: start, text: buffer.joined(separator: " "))) }
        return out
    }

    /// Every statement of every Swift file under `Sources/`.
    static func sourceStatements() throws -> [Statement] {
        let sources = root.appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return try files.flatMap { file -> [Statement] in
            let rel = file.path.hasPrefix(prefix) ? String(file.path.dropFirst(prefix.count)) : file.path
            return statements(in: try String(contentsOf: file, encoding: .utf8), path: rel)
        }
    }

    /// The argument text of each call to `name(` in `text` (between the matching parentheses).
    static func callArguments(_ name: String, in text: String) -> [String] {
        var out: [String] = []
        var search = text.startIndex
        while let r = text.range(of: name + "(", range: search..<text.endIndex) {
            var depth = 1
            var i = r.upperBound
            while i < text.endIndex, depth > 0 {
                if text[i] == "(" { depth += 1 } else if text[i] == ")" { depth -= 1 }
                if depth > 0 { i = text.index(after: i) }
            }
            out.append(String(text[r.upperBound..<min(i, text.endIndex)]))
            search = r.upperBound
        }
        return out
    }

    // MARK: Allow-list

    struct AllowEntry: Hashable {
        let path: String
        let snippet: String
        let count: Int
        let reason: String
    }

    /// `path | snippet | reason` (timeline) or `path | snippet | count | reason` (endless).
    /// `#` starts a comment line.
    static func allowList(_ name: String, counted: Bool) throws -> [AllowEntry] {
        let text = try String(contentsOf: testsDir.appendingPathComponent(name), encoding: .utf8)
        return text.components(separatedBy: "\n").compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, !t.hasPrefix("#") else { return nil }
            let parts = t.components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }
            if counted {
                guard parts.count == 4, let n = Int(parts[2]), n > 0 else {
                    return AllowEntry(path: t, snippet: "", count: 0, reason: "")
                }
                return AllowEntry(path: parts[0], snippet: parts[1], count: n, reason: parts[3])
            }
            guard parts.count == 3 else { return AllowEntry(path: t, snippet: "", count: 0, reason: "") }
            return AllowEntry(path: parts[0], snippet: parts[1], count: 1, reason: parts[2])
        }
    }

    // MARK: B3

    /// The forbidden patterns a statement matches, one per offending call.
    static func endlessPatterns(_ s: String) -> [String] {
        var out: [String] = []
        if s.contains("repeatForever") { out.append("repeatForever") }
        if s.contains("TimelineView(.animation") { out.append("TimelineView(.animation") }
        if s.contains(".repeatCount(.infinity") { out.append(".repeatCount(.infinity") }
        if s.range(of: #"repeatCount\s*=\s*(Float|Double|CGFloat)?\.infinity"#, options: .regularExpression) != nil {
            out.append("repeatCount = .infinity")
        }
        if s.range(of: #"\.repeating(?![\w(])"#, options: .regularExpression) != nil { out.append(".repeating") }
        if s.range(of: #"\.repeat\(\s*\.continuous"#, options: .regularExpression) != nil { out.append(".repeat(.continuous)") }
        // A symbol effect runs until stopped unless it is value-triggered. `isActive:` forms
        // (and bare `.symbolEffect(.pulse)`) must be allow-listed. `.contentTransition(.symbolEffect(`
        // is a one-shot transition, not an effect.
        let transitions = callArguments(".contentTransition", in: s).filter { $0.contains(".symbolEffect(") }.count
        let effects = callArguments(".symbolEffect", in: s)
        var skipped = 0
        for args in effects {
            if s.contains(".contentTransition(.symbolEffect(" + args), skipped < transitions {
                skipped += 1
                continue
            }
            if !args.contains("value:") { out.append(".symbolEffect without value:") }
        }
        // Indeterminate progress: ProgressView() / ProgressView("…") / ProgressView { … } without value:.
        for args in callArguments("ProgressView", in: s) where !args.contains("value:") {
            out.append("ProgressView without value:")
        }
        if s.range(of: #"ProgressView\s*\{"#, options: .regularExpression) != nil { out.append("ProgressView {") }
        return out
    }

    @Test func patternsCatchWhatTheyShould() {
        let bad = [
            "withAnimation(.easeInOut.repeatForever()) {", "TimelineView(.animation) { _ in",
            "a.repeatCount(.infinity, autoreverses: true)", "anim.repeatCount = .infinity",
            "anim.repeatCount = Float.infinity", ".symbolEffect(.pulse, options: .repeating, value: x)",
            ".symbolEffect(.variableColor.iterative, isActive: busy)", "ProgressView()", "ProgressView { Text(\"x\") }",
            "ProgressView(\"Loading\")",
            // Review fixes: bare effects, .repeat(.continuous), and calls split over several lines.
            "Image(systemName: \"wifi\").symbolEffect(.pulse)",
            ".symbolEffect(.breathe, options: .repeat(.continuous), value: tick)",
            ".symbolEffect(.bounce, options: .repeat(.continuous))",
        ]
        for line in bad { #expect(!Self.endlessPatterns(line).isEmpty, "\(line)") }

        let multiLine = """
        Image(systemName: "dot.radiowaves.left.and.right")
            .symbolEffect(
                .variableColor.iterative,
                isActive: model.isBusy
            )
        ProgressView(
            "Loading"
        )
        """
        let joined = Self.statements(in: multiLine, path: "x.swift")
        let hits = joined.flatMap { Self.endlessPatterns($0.text) }
        #expect(hits.contains(".symbolEffect without value:"), "\(joined.map(\.text))")
        #expect(hits.contains("ProgressView without value:"))
        #expect(joined.first { $0.text.contains("isActive") }?.number == 2)

        let good = [
            "ProgressView(value: 0.4)", "ProgressView(\"Copying\", value: done, total: all)",
            ".symbolEffect(.bounce, options: .nonRepeating, value: count)", "animation.repeatCount = 60",
            "timerScheduler.repeating(interval: 5) { }", "TimelineView(.everyMinute) { c in",
            ".contentTransition(.symbolEffect(.replace))", ".symbolEffectsRemoved()",
            ".symbolEffect(.bounce.up, options: .repeat(2), value: spark)",
        ]
        for line in good { #expect(Self.endlessPatterns(line).isEmpty, "\(line): \(Self.endlessPatterns(line))") }
        // Two spinners in one statement count twice.
        #expect(Self.endlessPatterns("HStack { ProgressView(); ProgressView() }").count == 2)
    }

    @Test func noEndlessAnimationAnywhere() throws {
        let allow = try Self.allowList("EndlessAnimationAllowList.txt", counted: true)
        for e in allow { #expect(!e.snippet.isEmpty && e.count > 0 && !e.reason.isEmpty, "malformed allow-list line: \(e.path)") }
        var used: [AllowEntry: Int] = [:]
        for st in try Self.sourceStatements() {
            for pattern in Self.endlessPatterns(st.text) {
                if let entry = allow.first(where: { $0.path == st.path && st.text.contains($0.snippet) && used[$0, default: 0] < $0.count }) {
                    used[entry, default: 0] += 1
                } else {
                    Issue.record("\(st.path):\(st.number): \(pattern) (\(st.text.prefix(160)))")
                }
            }
        }
        // The list only shrinks: an entry whose count is higher than what remains must be lowered.
        for e in allow where used[e, default: 0] < e.count {
            Issue.record("stale EndlessAnimationAllowList entry: \(e.path) | \(e.snippet) | \(e.count), found \(used[e, default: 0])")
        }
    }

    // MARK: B4

    /// The driver interval of a `TimelineView(` statement, if it is an allowed periodic driver.
    static func timelineInterval(_ line: String) -> String? {
        if line.range(of: #"TimelineView\(\s*\.everyMinute"#, options: .regularExpression) != nil { return ".everyMinute" }
        if let r = line.range(of: #"TimelineView\(\s*\.periodic\(from:[^,]+,\s*by:\s*([0-9.]+)\)"#, options: .regularExpression) {
            let match = String(line[r])
            let seconds = match.components(separatedBy: "by:").last?
                .trimmingCharacters(in: CharacterSet(charactersIn: " )")) ?? ""
            guard let s = Double(seconds), s >= 1 else { return nil }
            return ".periodic \(seconds)"
        }
        return nil
    }

    @Test func timelineIntervalParsing() {
        #expect(Self.timelineInterval("TimelineView(.everyMinute) { c in") == ".everyMinute")
        #expect(Self.timelineInterval("TimelineView(.periodic(from: .now, by: 1)) { _ in") == ".periodic 1")
        #expect(Self.timelineInterval("TimelineView(.periodic(from: .now, by: 0.5)) { _ in") == nil)
        #expect(Self.timelineInterval("TimelineView(.animation) { _ in") == nil)
        #expect(Self.timelineInterval("TimelineView(schedule) { _ in") == nil)
    }

    @Test func timelineAllowList() throws {
        let allow = try Self.allowList("TimelineAllowList.txt", counted: false)
        var used = Set<AllowEntry>()
        for st in try Self.sourceStatements() where st.text.contains("TimelineView(") {
            guard let interval = Self.timelineInterval(st.text) else {
                Issue.record("\(st.path):\(st.number): TimelineView must be .periodic at 1 s or slower or .everyMinute")
                continue
            }
            if let entry = allow.first(where: { $0.path == st.path && $0.snippet == interval }) {
                used.insert(entry)
            } else {
                Issue.record("\(st.path):\(st.number): TimelineView \(interval) is not in TimelineAllowList.txt")
            }
        }
        for e in allow where !used.contains(e) {
            Issue.record("stale TimelineAllowList entry: \(e.path) | \(e.snippet)")
        }
    }
}
