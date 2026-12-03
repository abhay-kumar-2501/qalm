import Foundation
import Testing

/// UI-PRD 8.1 B3 and B4: source scans over all of `Sources/` (comment lines ignored).
///
/// B3 `noEndlessAnimationAnywhere` (replaces `noRepeatForeverAnywhere`): no endless animation,
/// no indeterminate spinner, no `isActive:` symbol effect. Known uses in files this branch does
/// not rewrite yet are listed in `EndlessAnimationAllowList.txt`; the list only shrinks.
///
/// B4 `timelineAllowList`: every `TimelineView(` is `.periodic` at 1 s or slower or
/// `.everyMinute`, and is listed in `TimelineAllowList.txt`.
@Suite struct MotionContractTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
    static let testsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

    struct SourceLine {
        let path: String      // relative to the package root
        let number: Int
        let text: String      // trimmed
    }

    /// Every non-comment line of every Swift file under `Sources/`.
    static func sourceLines() throws -> [SourceLine] {
        let sources = root.appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        var out: [SourceLine] = []
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        for file in files {
            let rel = file.path.hasPrefix(prefix) ? String(file.path.dropFirst(prefix.count)) : file.path
            let text = try String(contentsOf: file, encoding: .utf8)
            for (i, raw) in text.components(separatedBy: "\n").enumerated() {
                let t = raw.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("//") || t.hasPrefix("*") || t.hasPrefix("/*") { continue }
                out.append(SourceLine(path: rel, number: i + 1, text: t))
            }
        }
        return out
    }

    struct AllowEntry: Hashable {
        let path: String
        let snippet: String
        let reason: String
    }

    /// `path | snippet | reason` per line; `#` starts a comment line.
    static func allowList(_ name: String) throws -> [AllowEntry] {
        let text = try String(contentsOf: testsDir.appendingPathComponent(name), encoding: .utf8)
        return text.components(separatedBy: "\n").compactMap { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, !t.hasPrefix("#") else { return nil }
            let parts = t.components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 3 else { return AllowEntry(path: t, snippet: "", reason: "") }
            return AllowEntry(path: parts[0], snippet: parts[1], reason: parts[2])
        }
    }

    // MARK: B3

    static let indefiniteEffects = ["pulse", "variableColor", "breathe", "rotate", "wiggle", "bounce"]

    /// The forbidden pattern a line matches, if any.
    static func endlessPattern(_ line: String) -> String? {
        if line.contains("repeatForever") { return "repeatForever" }
        if line.contains("TimelineView(.animation") { return "TimelineView(.animation" }
        if line.contains(".repeatCount(.infinity") { return ".repeatCount(.infinity" }
        if line.range(of: #"repeatCount\s*=\s*(Float|Double|CGFloat)?\.infinity"#, options: .regularExpression) != nil {
            return "repeatCount = .infinity"
        }
        if line.range(of: #"\.repeating(?![\w(])"#, options: .regularExpression) != nil { return ".repeating" }
        if line.contains(".symbolEffect("), line.contains("isActive:"),
           indefiniteEffects.contains(where: { line.contains(".\($0)") }) {
            return ".symbolEffect(isActive:)"
        }
        if !line.contains("value:") {
            if line.contains("ProgressView()") { return "ProgressView()" }
            if line.range(of: #"ProgressView\s*\{"#, options: .regularExpression) != nil { return "ProgressView {" }
            if line.range(of: #"ProgressView\(\s*""#, options: .regularExpression) != nil { return "ProgressView(\"" }
        }
        return nil
    }

    @Test func patternsCatchWhatTheyShould() {
        let bad = [
            "withAnimation(.easeInOut.repeatForever()) {", "TimelineView(.animation) { _ in",
            "a.repeatCount(.infinity, autoreverses: true)", "anim.repeatCount = .infinity",
            "anim.repeatCount = Float.infinity", ".symbolEffect(.pulse, options: .repeating, value: x)",
            ".symbolEffect(.variableColor.iterative, isActive: busy)", "ProgressView()", "ProgressView { Text(\"x\") }",
            "ProgressView(\"Loading\")",
        ]
        for line in bad { #expect(Self.endlessPattern(line) != nil, "\(line)") }
        let good = [
            "ProgressView(value: 0.4)", "ProgressView(\"Copying\", value: done, total: all)",
            ".symbolEffect(.bounce, options: .nonRepeating, value: count)", "animation.repeatCount = 60",
            "timerScheduler.repeating(interval: 5) { }", "TimelineView(.everyMinute) { c in",
            ".contentTransition(.symbolEffect(.replace))",
        ]
        for line in good { #expect(Self.endlessPattern(line) == nil, "\(line)") }
    }

    @Test func noEndlessAnimationAnywhere() throws {
        let allow = try Self.allowList("EndlessAnimationAllowList.txt")
        for e in allow { #expect(!e.snippet.isEmpty && !e.reason.isEmpty, "malformed allow-list line: \(e.path)") }
        var used = Set<AllowEntry>()
        for line in try Self.sourceLines() {
            guard let pattern = Self.endlessPattern(line.text) else { continue }
            if let entry = allow.first(where: { $0.path == line.path && line.text.contains($0.snippet) }) {
                used.insert(entry)
            } else {
                Issue.record("\(line.path):\(line.number): \(pattern) (\(line.text))")
            }
        }
        // The list only shrinks: an entry that matches nothing must be deleted.
        for e in allow where !used.contains(e) {
            Issue.record("stale EndlessAnimationAllowList entry: \(e.path) | \(e.snippet)")
        }
    }

    // MARK: B4

    /// The driver interval of a `TimelineView(` line, if it is an allowed periodic driver.
    static func timelineInterval(_ line: String) -> String? {
        if line.contains("TimelineView(.everyMinute") { return ".everyMinute" }
        if let r = line.range(of: #"TimelineView\(\.periodic\(from:[^,]+,\s*by:\s*([0-9.]+)\)"#, options: .regularExpression) {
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
        let allow = try Self.allowList("TimelineAllowList.txt")
        var used = Set<AllowEntry>()
        for line in try Self.sourceLines() where line.text.contains("TimelineView(") {
            guard let interval = Self.timelineInterval(line.text) else {
                Issue.record("\(line.path):\(line.number): TimelineView must be .periodic at 1 s or slower or .everyMinute")
                continue
            }
            if let entry = allow.first(where: { $0.path == line.path && $0.snippet == interval }) {
                used.insert(entry)
            } else {
                Issue.record("\(line.path):\(line.number): TimelineView \(interval) is not in TimelineAllowList.txt")
            }
        }
        for e in allow where !used.contains(e) {
            Issue.record("stale TimelineAllowList entry: \(e.path) | \(e.snippet)")
        }
    }
}
