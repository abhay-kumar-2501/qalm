import Foundation

/// One section of the command bar's results (spec 3.4).
public struct CommandSection: Identifiable, Sendable {
    public enum Kind: Sendable, Equatable {
        /// The best item, alone, when its score is at least `CommandSectioning.topHitThreshold`.
        case topHit
        /// Empty query: the highest-frecency items.
        case suggestions
        case group(CommandGroup)
        /// The fallback row ("Ask Claude"): no header, always last.
        case fallback
    }

    public var kind: Kind
    public var items: [CommandItem]

    public init(kind: Kind, items: [CommandItem]) {
        self.kind = kind
        self.items = items
    }

    public var id: String {
        switch kind {
        case .topHit: "top"
        case .suggestions: "suggestions"
        case .group(let group): group.rawValue
        case .fallback: "fallback"
        }
    }

    /// Header text; nil draws no header.
    public var title: String? {
        switch kind {
        case .topHit: "Top hit"
        case .suggestions: "Suggestions"
        case .group(let group): group.title
        case .fallback: nil
        }
    }
}

/// Groups merged rows into sections (spec 3.4). Pure; O(n) over the merged rows.
///
/// - Sections appear in `order`; an empty section is dropped.
/// - Inside a section the merge order is kept, and each section is capped (`CommandGroup.cap`).
/// - The best non-fallback item becomes the top hit when its score is at least 0.90; the
///   section it came from moves directly under it.
/// - At most one fallback row, always last.
public enum CommandSectioning {
    public static let topHitThreshold = 0.90
    /// The merge limit for the sectioned view (`CommandRanking.merge(_, limit:)`).
    public static let mergeLimit = 48

    /// Fixed section order.
    public static let order: [CommandGroup] = [.answers, .apps, .commands, .links, .files, .emoji, .snippets]

    public static func sections(from items: [CommandItem]) -> [CommandSection] {
        var fallback: CommandItem?
        var rest: [CommandItem] = []
        rest.reserveCapacity(items.count)
        for item in items {
            if item.isFallback {
                if fallback == nil { fallback = item }
            } else {
                rest.append(item)
            }
        }
        // Merge order is score order, so the best item is the first with the highest score.
        var topIndex: Int?
        for (index, item) in rest.enumerated() where topIndex == nil || item.score > rest[topIndex!].score {
            topIndex = index
        }
        var top: CommandItem?
        if let topIndex, rest[topIndex].score >= topHitThreshold {
            top = rest.remove(at: topIndex)
        }
        var buckets: [CommandGroup: [CommandItem]] = [:]
        for item in rest {
            let group = item.resolvedGroup
            if buckets[group, default: []].count < group.cap { buckets[group, default: []].append(item) }
        }
        var groups = order
        if let top {
            let topGroup = top.resolvedGroup
            if let index = groups.firstIndex(of: topGroup) {
                groups.remove(at: index)
                groups.insert(topGroup, at: 0)
            }
        }
        var sections: [CommandSection] = []
        if let top { sections.append(CommandSection(kind: .topHit, items: [top])) }
        for group in groups {
            if let bucket = buckets[group], !bucket.isEmpty {
                sections.append(CommandSection(kind: .group(group), items: bucket))
            }
        }
        if let fallback { sections.append(CommandSection(kind: .fallback, items: [fallback])) }
        return sections
    }

    /// Rows in the order they are drawn (the hero card counts as one row).
    public static func flatten(_ sections: [CommandSection]) -> [CommandItem] {
        sections.flatMap(\.items)
    }

    /// Index in `flatten(sections)` of the first row of the section after (`delta` 1) or before
    /// (`delta` -1) the one holding `index`. Wraps. Used by ⌥↑ ⌥↓.
    public static func sectionJump(from index: Int, delta: Int, in sections: [CommandSection]) -> Int {
        var starts: [Int] = []
        var running = 0
        for section in sections where !section.items.isEmpty {
            starts.append(running)
            running += section.items.count
        }
        guard !starts.isEmpty else { return 0 }
        let current = starts.lastIndex { $0 <= index } ?? 0
        if delta < 0, index > starts[current] { return starts[current] }
        let next = (current + (delta < 0 ? -1 : 1) + starts.count) % starts.count
        return starts[next]
    }
}
