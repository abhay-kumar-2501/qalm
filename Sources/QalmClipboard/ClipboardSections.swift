import Foundation
import QalmCore

/// Day grouping of the history list (design spec 6.1). Pure: `now` and the calendar are
/// passed in.
enum ClipboardSections {
    enum Bucket: Hashable, Sendable {
        case pinned, today, yesterday, thisWeek
        case month(year: Int, month: Int)
    }

    static func bucket(for date: Date, now: Date, calendar: Calendar) -> Bucket {
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return .yesterday }
        if date < now, calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return .thisWeek }
        let parts = calendar.dateComponents([.year, .month], from: date)
        return .month(year: parts.year ?? 0, month: parts.month ?? 1)
    }

    static func title(for bucket: Bucket, now: Date, calendar: Calendar) -> String {
        switch bucket {
        case .pinned: return "Pinned"
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .thisWeek: return "Earlier this week"
        case .month(let year, let month):
            let names = calendar.standaloneMonthSymbols
            let name = names.indices.contains(month - 1) ? names[month - 1] : "\(month)"
            return year == calendar.component(.year, from: now) ? name : "\(name) \(year)"
        }
    }

    static func id(for bucket: Bucket) -> String {
        switch bucket {
        case .pinned: "pinned"
        case .today: "today"
        case .yesterday: "yesterday"
        case .thisWeek: "week"
        case .month(let year, let month): "month-\(year)-\(month)"
        }
    }

    /// Without a query: Pinned, Today, Yesterday, Earlier this week, then months, in the order
    /// of `rows` (newest first). With a query: one flat "Results" section in rank order.
    static func sections(for rows: [ClipboardItem], isSearching: Bool, now: Date,
                         calendar: Calendar) -> [SelectionListSection<ClipboardItem>] {
        guard !rows.isEmpty else { return [] }
        if isSearching { return [SelectionListSection(id: "results", title: "Results", items: rows)] }
        var order: [Bucket] = []
        var groups: [Bucket: [ClipboardItem]] = [:]
        for item in rows {
            let bucket = item.isPinned ? .pinned : self.bucket(for: item.date, now: now, calendar: calendar)
            if groups[bucket] == nil { order.append(bucket) }
            groups[bucket, default: []].append(item)
        }
        // Pinned always leads; the rest keep first-seen (newest first) order.
        let ordered = order.filter { $0 == .pinned } + order.filter { $0 != .pinned }
        return ordered.map { bucket in
            SelectionListSection(id: id(for: bucket), title: title(for: bucket, now: now, calendar: calendar),
                                 items: groups[bucket] ?? [])
        }
    }

    /// Trailing time of a row: the time today, the weekday this week, the date before
    /// (with the year when it is not this year).
    static func timeLabel(for date: Date, now: Date, calendar: Calendar, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = calendar.timeZone
        let template: String
        switch bucket(for: date, now: now, calendar: calendar) {
        case .today: template = "jmm"
        case .yesterday, .thisWeek: template = "EEE"
        default:
            template = calendar.component(.year, from: date) == calendar.component(.year, from: now) ? "dMMM" : "dMMMy"
        }
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }
}
