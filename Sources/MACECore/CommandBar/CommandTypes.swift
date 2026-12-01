import AppKit

public struct CommandQuery: Sendable, Equatable {
    public let text: String
    public let sequence: UInt64              // increases with every keystroke
    public init(text: String, sequence: UInt64) {
        self.text = text
        self.sequence = sequence
    }
}

public enum CommandIcon: Sendable {
    case symbol(String)                      // SF Symbol name
    case fileIcon(URL)                       // NSWorkspace icon for the path
    case none
}

public enum CommandOutcome: Sendable {
    case dismiss
    case keepOpen
    case replaceQuery(String)
}

@MainActor public struct CommandContext {
    public let query: CommandQuery
    public let host: any CommandBarHosting
    public let targetApp: NSRunningApplication?   // frontmost app when the bar opened
    public init(query: CommandQuery, host: any CommandBarHosting, targetApp: NSRunningApplication?) {
        self.query = query
        self.host = host
        self.targetApp = targetApp
    }
}

public typealias CommandAction = @MainActor (CommandContext) async -> CommandOutcome

public struct CommandItem: Identifiable, Sendable {
    public let id: String                    // stable across queries: "<providerID>:<key>"
    public var title: String
    public var subtitle: String?
    public var icon: CommandIcon
    public var score: Double                 // 0...1, see scoring table
    public var isFallback: Bool              // fallbacks always sort last
    public var action: CommandAction         // Return
    public var secondary: [(title: String, action: CommandAction)]   // ⌘Return, then ⌘K menu
    public init(id: String, title: String, subtitle: String? = nil, icon: CommandIcon = .none,
                score: Double, isFallback: Bool = false, action: @escaping CommandAction,
                secondary: [(title: String, action: CommandAction)] = []) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.score = score
        self.isFallback = isFallback
        self.action = action
        self.secondary = secondary
    }
}

@MainActor public protocol CommandProvider: AnyObject {
    var id: String { get }
    var feature: FeatureID { get }
    /// Yield zero or more complete snapshots; each replaces this provider's previous items.
    /// The host cancels the consuming task when the query changes or the bar closes;
    /// providers must stop work on cancellation. Called for the empty query too.
    func results(for query: CommandQuery) -> AsyncStream<[CommandItem]>
}

@MainActor public protocol CommandBarHosting: AnyObject {
    func register(_ provider: any CommandProvider)
    func unregister(providerID: String)
    func show(prefill: String?)
    func hide()
    var isVisible: Bool { get }
}

/// Ordering rule of section 3.5: score descending, then provider registration order, then the
/// provider's own order. At most `limit` rows.
///
/// Fallback row: at most one fallback item is shown (the first by provider registration order,
/// so a second feature claiming the fallback row cannot push out the first), it is always the
/// last row, and it keeps its slot even when other results would fill every row.
public enum CommandRanking {
    public static let maxRows = 9

    /// `snapshots` must be in provider registration order.
    public static func merge(_ snapshots: [[CommandItem]], limit: Int = maxRows) -> [CommandItem] {
        var keyed: [(item: CommandItem, provider: Int, index: Int)] = []
        for (p, items) in snapshots.enumerated() {
            for (i, item) in items.enumerated() { keyed.append((item, p, i)) }
        }
        let limit = max(limit, 0)
        guard limit > 0 else { return [] }
        let fallback = keyed.first { $0.item.isFallback }?.item
        keyed.removeAll { $0.item.isFallback }
        keyed.sort { a, b in
            if a.item.score != b.item.score { return a.item.score > b.item.score }
            if a.provider != b.provider { return a.provider < b.provider }
            return a.index < b.index
        }
        var rows = keyed.prefix(fallback == nil ? limit : limit - 1).map(\.item)
        if let fallback { rows.append(fallback) }
        return rows
    }
}
