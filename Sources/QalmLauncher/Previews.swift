import AppKit
import QalmCore
import SwiftUI

/// Detail-pane previews and row accessories of the launcher's rows (design spec 3.5, 3.8).
/// Builders are pure where they can be; the views read nothing from disk until they are shown.
@MainActor enum LauncherPreviews {
    // MARK: Apps and files

    /// Bundle IDs of every running app: one read per query.
    static func runningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    /// The modified date of a hit as a short trailing caption; nil when the hit has none
    /// (no extra file I/O per keystroke).
    static func fileAccessory(_ hit: FileHit, now: Date, calendar: Calendar = .current) -> CommandAccessory? {
        hit.modified.map { .text(shortDate($0, now: now, calendar: calendar)) }
    }

    /// "Today", "Yesterday", "Tue" (this week), "28 Nov" (this year), "28 Nov 2024". Pure.
    nonisolated static func shortDate(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let day = calendar.startOfDay(for: date), today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
        if days == 0 { return "Today" }
        if days == 1 { return "Yesterday" }
        if days > 1 && days < 7, let weekday = parts.weekday { return DateText.weekdayShort[(weekday - 1) % 7] }
        let dayMonth = "\(parts.day ?? 1) \(DateText.monthShort[((parts.month ?? 1) - 1) % 12])"
        if calendar.component(.year, from: now) == parts.year { return dayMonth }
        return "\(dayMonth) \(parts.year ?? 0)"
    }

    // MARK: Scripts

    /// Facts of a script for its preview: mode, arguments, timeout, file.
    nonisolated static func scriptFacts(_ entry: ScriptEntry) -> [CommandFact] {
        var rows: [CommandFact] = []
        if entry.isRunnable {
            rows.append(CommandFact("Mode", modeText(entry.metadata.mode)))
            rows.append(CommandFact("Arguments", entry.metadata.arguments.isEmpty
                ? "None" : entry.metadata.arguments.map { "<\($0)>" }.joined(separator: " ")))
            rows.append(CommandFact("Timeout", timeoutText(entry.metadata.timeout)))
        } else {
            rows.append(CommandFact("Refused", entry.refusal?.reason ?? "unknown"))
        }
        rows.append(CommandFact("File", (entry.url.path as NSString).abbreviatingWithTildeInPath))
        return rows
    }

    nonisolated static func modeText(_ mode: ScriptMode) -> String {
        switch mode {
        case .output: "Output in a panel"
        case .inline: "First line in the row"
        case .silent: "Silent, result as a notice"
        }
    }

    nonisolated static func timeoutText(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole) s" }
        if whole % 60 == 0 { return "\(whole / 60) min" }
        return "\(whole / 60) min \(whole % 60) s"
    }

    /// The danger state as a badge: what it says and how loud.
    nonisolated static func dangerBadge(_ entry: ScriptEntry, danger: ScriptDanger) -> (text: String, state: MetricState) {
        if !entry.isRunnable { return ("Refused", .warning) }
        if !danger.risks.isEmpty { return ("Asks first: risky commands", .warning) }
        if danger.isDangerous { return ("Asks first", .caution) }
        return ("Runs without asking", .normal)
    }

    static func script(_ entry: ScriptEntry, danger: ScriptDanger) -> CommandPreview {
        let facts = scriptFacts(entry)
        let badge = dangerBadge(entry, danger: danger)
        let reasons = entry.isRunnable ? danger.reasons : []
        return .custom {
            AnyView(ScriptPreviewView(title: entry.title, facts: facts, badge: badge, reasons: reasons, head: entry.head))
        }
    }

    // MARK: Quicklinks

    /// The expanded URL split into literal template text and the typed arguments (which the
    /// preview draws semibold). Mirrors `QuicklinkTemplate.expand`; nil when it would fail.
    nonisolated static func quicklinkParts(template: String, arguments: String) -> [(text: String, isArgument: Bool)]? {
        guard case .success = QuicklinkTemplate.expand(template, arguments: arguments) else { return nil }
        let template = template.trimmingCharacters(in: .whitespaces)
        let whole = arguments.trimmingCharacters(in: .whitespaces)
        let words = whole.split(whereSeparator: \.isWhitespace).map(String.init)
        var parts: [(text: String, isArgument: Bool)] = []
        var literal = ""
        var rest = Substring(template)
        func flush() { if !literal.isEmpty { parts.append((literal, false)); literal = "" } }
        while let first = rest.first {
            if first == "{", let close = rest.firstIndex(of: "}") {
                let name = rest[rest.index(after: rest.startIndex)..<close]
                var value: String?
                if name == "query" { value = QuicklinkTemplate.encode(whole) }
                else if name.count == 1, let index = Int(name), (1...9).contains(index) {
                    value = index <= words.count ? QuicklinkTemplate.encode(words[index - 1]) : ""
                }
                if let value {
                    flush()
                    if !value.isEmpty { parts.append((value, true)) }
                    rest = rest[rest.index(after: close)...]
                    continue
                }
            }
            literal.append(first)
            rest = rest.dropFirst()
        }
        flush()
        return parts
    }

    static func quicklink(_ link: Quicklink, arguments: String) -> CommandPreview? {
        guard let parts = quicklinkParts(template: link.urlTemplate, arguments: arguments),
              case .success(let url) = QuicklinkTemplate.expand(link.urlTemplate, arguments: arguments) else { return nil }
        let name = link.name
        let bundleID = link.appBundleID
        var facts = [CommandFact("Keyword", link.keyword)]
        let typed = arguments.trimmingCharacters(in: .whitespaces)
        facts.append(CommandFact("Your text", typed.isEmpty ? "Type it after the keyword" : typed))
        return .custom {
            AnyView(QuicklinkPreviewView(name: name, parts: parts, url: url, appBundleID: bundleID, facts: facts))
        }
    }
}

/// Short English month and weekday names, so captions do not change with the locale's format.
enum DateText {
    static let monthShort = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    static let weekdayShort = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    static let weekdayLong = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
}

// MARK: Views

/// A label–value grid in the detail pane.
struct PreviewFactsGrid: View {
    let facts: [CommandFact]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(facts, id: \.self) { fact in
                GridRow {
                    Text(fact.label)
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                    Text(fact.value)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.callout)
    }
}

/// Script command preview: title, danger badge, facts and the first 20 lines tinted.
struct ScriptPreviewView: View {
    let title: String
    let facts: [CommandFact]
    let badge: (text: String, state: MetricState)
    let reasons: [String]
    let head: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "terminal")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                StatusBadge(badge.text, state: badge.state)
            }
            if !reasons.isEmpty {
                Text("Asks before running: " + reasons.joined(separator: "; ") + ".")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PreviewFactsGrid(facts: facts)
            if !head.isEmpty {
                // At most 20 lines: no scroll view needed, the well clips what does not fit.
                let well = RoundedRectangle(cornerRadius: 8, style: .continuous)
                well.fill(.quaternary.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topLeading) {
                        Text(CodeTint.attributed(head, language: nil))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(10)
                    }
                    .clipShape(well)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("First lines of the script")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Quicklink preview: the URL that Return opens, the typed arguments semibold, and the app
/// that opens it.
struct QuicklinkPreviewView: View {
    let name: String
    let parts: [(text: String, isArgument: Bool)]
    let url: URL
    let appBundleID: String?
    let facts: [CommandFact]
    @State private var app: (name: String, icon: NSImage)?

    private var urlText: AttributedString {
        var result = AttributedString()
        for part in parts {
            var piece = AttributedString(part.text)
            piece.font = part.isArgument ? .callout.monospaced().weight(.semibold) : .callout.monospaced()
            piece.foregroundColor = part.isArgument ? Color(nsColor: .labelColor) : Color(nsColor: .secondaryLabelColor)
            result += piece
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "link")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
            }
            Text(urlText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Opens \(url.absoluteString)")
            if let app {
                HStack(spacing: 8) {
                    Image(nsImage: app.icon)
                        .resizable()
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                    Text("Opens in \(app.name)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            PreviewFactsGrid(facts: facts)
            Text("Nothing is requested until you press Return.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: url) { app = Self.openingApp(for: url, bundleID: appBundleID) }
    }

    /// The app named by the quicklink, else the default handler of the URL.
    static func openingApp(for url: URL, bundleID: String?) -> (name: String, icon: NSImage)? {
        let workspace = NSWorkspace.shared
        let appURL = bundleID.flatMap { workspace.urlForApplication(withBundleIdentifier: $0) }
            ?? workspace.urlForApplication(toOpen: url)
        guard let appURL else { return nil }
        let name = FileManager.default.displayName(atPath: appURL.path).replacingOccurrences(of: ".app", with: "")
        return (name, IconCache.shared.icon(forFile: appURL))
    }
}
