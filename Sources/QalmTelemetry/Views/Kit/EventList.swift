import QalmCore
import SwiftUI

/// The symbol of an event row (spec 4.14), chosen by keyword.
enum EventSymbol: Equatable, Sendable {
    case sleep, wake, lock, neutral

    var systemName: String {
        switch self {
        case .sleep: "moon.fill"
        case .wake: "sun.max.fill"
        case .lock: "lock.fill"
        case .neutral: "circle.fill"
        }
    }

    /// The first word that names an event wins ("Wake from sleep" is a wake, "Sleep (clamshell),
    /// wake in 2 h" a sleep). Words are matched whole, with endings: sleep, sleeping; wake,
    /// DarkWake; lock, locked, unlock. Anything else ("block", "Connected") is neutral.
    static func of(_ text: String) -> EventSymbol {
        for word in text.lowercased().split(whereSeparator: { !$0.isLetter }) {
            if word.hasPrefix("sleep") { return .sleep }
            if word.hasPrefix("wake") || word.hasSuffix("wake") { return .wake }
            if word.hasPrefix("lock") || word.hasPrefix("unlock") { return .lock }
        }
        return .neutral
    }
}

/// Pure helpers for `EventList`.
enum EventListGeometry {
    /// The rows to show, in the log's own order (oldest first, newest last), capped to the last
    /// `limit`, and how many earlier ones were left out.
    static func visible(_ rows: [EventLines.Row], limit: Int) -> (shown: [EventLines.Row], hidden: Int) {
        let n = max(limit, 1)
        guard rows.count > n else { return (rows, 0) }
        return (Array(rows.suffix(n)), rows.count - n)
    }

    /// 0…1 length of the 40 pt level bar for a percentage; a value above 100 (a multi-core
    /// process) fills the bar.
    static func levelFraction(_ percent: Double) -> Double {
        guard percent.isFinite else { return 0 }
        return min(max(percent / 100, 0), 1)
    }
}

/// A text-log metric as rows (spec 4.14): `system.sleepLog`, `bluetooth.connectEvents`,
/// `audio.clients`, `cpu.top`. 24 pt rows: a symbol per keyword, the time in `.caption`
/// monospaced digits (secondary) when the line starts with one, the text in `.body`, and for a
/// row with a trailing percentage (`cpu.top`) a 40 pt level bar and the number. A line that does
/// not parse is shown verbatim.
///
/// Shows the last `limit` rows, newest last (the order of the log), with a caption for how many
/// earlier ones are hidden.
struct EventList: View {
    var rows: [EventLines.Row]
    var limit: Int = 8
    var label: String = "Events"
    /// What to say when the log is empty; nil draws nothing.
    var emptyText: String? = "Nothing logged yet"

    static let rowHeight: CGFloat = 24
    static let levelWidth: CGFloat = 40

    var body: some View {
        let visible = EventListGeometry.visible(rows, limit: limit)
        VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty {
                if let emptyText {
                    Text(emptyText).font(.body).foregroundStyle(.secondary)
                        .frame(height: Self.rowHeight, alignment: .leading)
                }
            } else {
                if visible.hidden > 0 {
                    Text("\(visible.hidden) earlier")
                        .font(.caption).foregroundStyle(.tertiary)
                        .frame(height: Self.rowHeight, alignment: .leading)
                }
                ForEach(visible.shown) { row in
                    EventRow(row: row)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

/// One 24 pt row of an `EventList`.
struct EventRow: View {
    var row: EventLines.Row

    var body: some View {
        let symbol = EventSymbol.of(row.text)
        HStack(spacing: 8) {
            Image(systemName: symbol.systemName)
                .font(symbol == .neutral ? .caption2 : .caption)
                .imageScale(symbol == .neutral ? .small : .medium)
                .foregroundStyle(symbol == .neutral ? .tertiary : .secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            if let time = row.time {
                Text(time).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            Text(row.text).font(.body).foregroundStyle(.primary).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if let percent = row.percent {
                LevelBar(fraction: EventListGeometry.levelFraction(percent))
                    .frame(width: EventList.levelWidth, height: 4)
                Text("\(Int(percent.rounded()))%").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .frame(minWidth: 32, alignment: .trailing)
            }
        }
        .frame(height: EventList.rowHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(row))
    }

    /// "14:02, Sleep" or "WindowServer, 12 percent".
    static func spoken(_ row: EventLines.Row) -> String {
        var parts: [String] = []
        if let time = row.time { parts.append(time) }
        parts.append(row.text)
        if let percent = row.percent { parts.append("\(Int(percent.rounded())) percent") }
        return parts.joined(separator: ", ")
    }
}

/// The 40 pt level bar of a `cpu.top` style row.
struct LevelBar: View {
    var fraction: Double

    var body: some View {
        Canvas { context, size in
            let track = CGRect(origin: .zero, size: size)
            context.fill(Path(roundedRect: track, cornerRadius: size.height / 2), with: .color(InstrumentInk.track))
            let w = size.width * CGFloat(fraction)
            if w > 0 {
                context.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: max(w, size.height), height: size.height),
                                  cornerRadius: size.height / 2), with: .color(.accentColor))
            }
        }
        .accessibilityHidden(true)
    }
}
