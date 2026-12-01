import Foundation

/// How often and how recently a command bar row was run (spec 3.4, frecency). Enough is kept
/// to draw the row as an empty-query suggestion without asking its provider.
public struct CommandUsageRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String?
    /// SF Symbol name of the row's icon, when it had one.
    public var symbol: String?
    /// File path of the row's icon (`CommandIcon.fileIcon`), when it had one.
    public var iconPath: String?
    public var count: Int
    public var lastUsed: Date
    /// "Add to favourites": always listed first among suggestions.
    public var pinned: Bool

    public init(id: String, title: String, subtitle: String? = nil, symbol: String? = nil, iconPath: String? = nil,
                count: Int = 0, lastUsed: Date, pinned: Bool = false) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.iconPath = iconPath
        self.count = count
        self.lastUsed = lastUsed
        self.pinned = pinned
    }

    /// The record's icon as a command icon.
    public var icon: CommandIcon {
        if let iconPath { return .fileIcon(URL(fileURLWithPath: iconPath)) }
        if let symbol { return .symbol(symbol) }
        return .none
    }
}

/// Where the command bar keeps frecency (set by the shell; nil keeps no history).
@MainActor public protocol CommandUsageStoring: AnyObject {
    /// All records, any order.
    var records: [CommandUsageRecord] { get }
    /// One more run of `item` now.
    func recordRun(of item: CommandItem, at date: Date)
    /// Pins or unpins `id` to the suggestions (no-op when it has never run).
    func setPinned(_ pinned: Bool, id: String)
    /// Drops `id` (its provider no longer offers it).
    func remove(id: String)
    /// Forgets everything ("Reset suggestions").
    func reset()
}

/// Frecency maths (spec 3.4). Pure.
public enum Frecency {
    /// Scores at or above this are never boosted (an exact match needs no help).
    public static let boostCeiling = 0.95
    public static let maxBoost = 0.08
    /// Records kept.
    public static let capacity = 300

    /// 1 within a day, 0.5 within a week, 0.25 after.
    public static func recencyFactor(lastUsed: Date, now: Date) -> Double {
        let age = now.timeIntervalSince(lastUsed)
        if age <= 86_400 { return 1 }
        if age <= 7 * 86_400 { return 0.5 }
        return 0.25
    }

    /// `min(0.08, 0.02 × log2(1 + count)) × recencyFactor`.
    public static func boost(count: Int, lastUsed: Date, now: Date) -> Double {
        guard count > 0 else { return 0 }
        return min(maxBoost, 0.02 * log2(1 + Double(count))) * recencyFactor(lastUsed: lastUsed, now: now)
    }

    /// Adds the boost to every item scored below the ceiling. Fallbacks and answers are left
    /// alone. Boosted scores never reach the ceiling, so an exact match still wins.
    public static func apply(to items: [CommandItem], records: [String: CommandUsageRecord], now: Date) -> [CommandItem] {
        guard !records.isEmpty else { return items }
        return items.map { item in
            guard !item.isFallback, item.score < boostCeiling, item.resolvedGroup != .answers,
                  let record = records[item.id] else { return item }
            var boosted = item
            boosted.score = min(boostCeiling - 0.0001, item.score + boost(count: record.count, lastUsed: record.lastUsed, now: now))
            return boosted
        }
    }

    /// Empty-query suggestions: pinned first (most recent first), then by boost, then recency.
    public static func suggestions(from records: [CommandUsageRecord], now: Date, limit: Int = 5) -> [CommandUsageRecord] {
        records.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            let ba = boost(count: a.count, lastUsed: a.lastUsed, now: now)
            let bb = boost(count: b.count, lastUsed: b.lastUsed, now: now)
            if ba != bb { return ba > bb }
            return a.lastUsed > b.lastUsed
        }
        .prefix(limit)
        .map { $0 }
    }

    /// `records` after one run of `item`: count + 1, title and icon refreshed; least recently
    /// used unpinned records dropped beyond `capacity`.
    public static func recording(_ item: CommandItem, at date: Date, into records: [CommandUsageRecord],
                                 capacity: Int = Frecency.capacity) -> [CommandUsageRecord] {
        var records = records
        var symbol: String?
        var iconPath: String?
        switch item.icon {
        case .symbol(let name): symbol = name
        case .fileIcon(let url): iconPath = url.path
        case .none: break
        }
        if let index = records.firstIndex(where: { $0.id == item.id }) {
            records[index].count += 1
            records[index].lastUsed = date
            records[index].title = item.title
            records[index].subtitle = item.subtitle
            records[index].symbol = symbol
            records[index].iconPath = iconPath
        } else {
            records.append(CommandUsageRecord(id: item.id, title: item.title, subtitle: item.subtitle,
                                              symbol: symbol, iconPath: iconPath, count: 1, lastUsed: date))
        }
        if records.count > capacity {
            let evictable = records.enumerated().filter { !$0.element.pinned }
                .sorted { $0.element.lastUsed < $1.element.lastUsed }
                .prefix(records.count - capacity)
                .map(\.offset)
            for index in evictable.sorted(by: >) { records.remove(at: index) }
        }
        return records
    }

    /// Whether an item may be remembered at all: fallbacks, answers and one-off notes are not.
    public static func isRecordable(_ item: CommandItem) -> Bool {
        !item.isFallback && item.resolvedGroup != .answers
    }
}

public extension SettingKey where Value == [CommandUsageRecord] {
    /// `launcher.usage`: frecency records (spec 3.4), at most 300.
    static var launcherUsage: SettingKey<[CommandUsageRecord]> { SettingKey("launcher.usage", default: []) }
}

/// `CommandUsageStoring` over the settings store (`launcher.usage`).
@MainActor public final class SettingsCommandUsageStore: CommandUsageStoring {
    private let settings: any SettingsStoring
    private let now: @MainActor () -> Date

    public init(settings: any SettingsStoring, now: @escaping @MainActor () -> Date = { Date() }) {
        self.settings = settings
        self.now = now
    }

    public var records: [CommandUsageRecord] { settings.get(.launcherUsage) }

    public func recordRun(of item: CommandItem, at date: Date) {
        guard Frecency.isRecordable(item) else { return }
        settings.set(.launcherUsage, Frecency.recording(item, at: date, into: records))
    }

    public func setPinned(_ pinned: Bool, id: String) {
        var records = records
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].pinned = pinned
        settings.set(.launcherUsage, records)
    }

    public func remove(id: String) {
        var records = records
        records.removeAll { $0.id == id }
        settings.set(.launcherUsage, records)
    }

    public func reset() { settings.set(.launcherUsage, []) }
}

/// The preview pane setting (`launcher.detailPane`, spec 3.8).
public enum CommandDetailPaneMode: String, Codable, Sendable, CaseIterable {
    case auto, always, never

    public var title: String {
        switch self {
        case .auto: "Automatic"
        case .always: "Always"
        case .never: "Never"
        }
    }
}

public extension SettingKey where Value == CommandDetailPaneMode {
    /// `launcher.detailPane`, default automatic.
    static var launcherDetailPane: SettingKey<CommandDetailPaneMode> { SettingKey("launcher.detailPane", default: .auto) }
}

public extension SettingKey where Value == Bool {
    /// `launcher.escClearsFirst`, default on: Esc clears a non-empty field before closing.
    static var launcherEscClearsFirst: SettingKey<Bool> { SettingKey("launcher.escClearsFirst", default: true) }
}
