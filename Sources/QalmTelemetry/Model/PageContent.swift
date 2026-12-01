import Foundation
import QalmCore

/// A titled group of metrics on a page.
public struct PageSection: Sendable, Identifiable {
    public let title: String
    public let descriptors: [MetricDescriptor]
    public var id: String { title }
}

/// What a page shows for the catalogue the hub has right now (spec 7.2: "a page lists only
/// metrics present in `sensors.catalog`").
public enum PageContent {
    /// Sections of a data page, or one "Matches" section across all pages for a filter (⌘F).
    /// The Overview has no generic sections; it is a view.
    public static func sections(page: TelemetryPage, catalog: [MetricDescriptor], filter: String) -> [PageSection] {
        let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let needle = filter.trimmingCharacters(in: .whitespaces).lowercased()
        if !needle.isEmpty {
            let matches = shown(catalog).filter {
                $0.title.lowercased().contains(needle) || $0.id.rawValue.lowercased().contains(needle)
            }
            return matches.isEmpty ? [] : [PageSection(title: "Matches", descriptors: matches)]
        }
        guard let category = page.category else { return [] }
        var result: [PageSection] = []
        var placed = Set<MetricID>()
        for section in TelemetryLayout.sections(for: category) {
            let present = section.ids.compactMap { byID[$0] }
            placed.formUnion(present.map(\.id))
            if !present.isEmpty { result.append(PageSection(title: section.title, descriptors: present)) }
        }
        // Declared by a probe but unknown to the taxonomy: still shown, on the page the probe named.
        let other = catalog.filter { $0.category == category && !placed.contains($0.id) && MetricTaxonomy.leaf($0.id) == nil }
        if !other.isEmpty { result.append(PageSection(title: "Other", descriptors: other)) }
        return result
    }

    /// Every catalogue metric the dashboard may show: N leaves never.
    static func shown(_ catalog: [MetricDescriptor]) -> [MetricDescriptor] {
        catalog.filter { MetricTaxonomy.leaf($0.id)?.status != .notAvailable }
    }

    /// The tiles of a page: its sections without the metrics its hero draws (spec 5: a hero
    /// "claims" what it shows). While filtering, every match is a tile.
    public static func tileSections(page: TelemetryPage, catalog: [MetricDescriptor], filter: String) -> [PageSection] {
        let all = sections(page: page, catalog: catalog, filter: filter)
        guard filter.trimmingCharacters(in: .whitespaces).isEmpty else { return all }
        let claimed = TelemetryLayout.claimed(by: page)
        guard !claimed.isEmpty else { return all }
        return all.compactMap { section in
            let rest = section.descriptors.filter { !claimed.contains($0.id) }
            return rest.isEmpty ? nil : PageSection(title: section.title, descriptors: rest)
        }
    }

    /// The metrics a page subscribes to: for the Overview the metrics it draws, for a filter its
    /// matches, for a data page its sections plus the other-category metrics its hero needs
    /// (`TelemetryLayout.heroExtras`). Only metrics in the catalogue.
    public static func ids(page: TelemetryPage, catalog: [MetricDescriptor], filter: String) -> [MetricID] {
        let filtering = !filter.trimmingCharacters(in: .whitespaces).isEmpty
        let present = Set(catalog.map(\.id))
        if page == .overview, !filtering {
            return TelemetryLayout.overviewIDs.filter { present.contains($0) }
        }
        let listed = sections(page: page, catalog: catalog, filter: filter).flatMap { $0.descriptors.map(\.id) }
        guard !filtering else { return listed }
        let extras = TelemetryLayout.heroExtras(for: page).filter { present.contains($0) && !listed.contains($0) }
        return listed + extras
    }

    /// Everything selectable on screen, in reticle order: the hero's metrics in reading order,
    /// then the tiles (spec 11: "reticleIDs gains the hero's IDs in reading order").
    public static func reticleIDs(page: TelemetryPage, catalog: [MetricDescriptor], filter: String) -> [MetricID] {
        let tiles = tileSections(page: page, catalog: catalog, filter: filter).flatMap { $0.descriptors.map(\.id) }
        guard filter.trimmingCharacters(in: .whitespaces).isEmpty else { return tiles }
        let present = Set(catalog.map(\.id))
        var seen = Set<MetricID>()
        let hero = TelemetryLayout.heroIDs(for: page).filter { present.contains($0) && seen.insert($0).inserted }
        return hero + tiles.filter { !seen.contains($0) }
    }

    /// Whether a rail entry has anything to show (otherwise it is dimmed).
    public static func hasData(page: TelemetryPage, catalog: [MetricDescriptor]) -> Bool {
        if page == .overview { return !ids(page: page, catalog: catalog, filter: "").isEmpty }
        return !sections(page: page, catalog: catalog, filter: "").isEmpty
    }
}

/// Moves the reticle between cards (spec 7.4: arrows move the reticle).
public enum Reticle {
    public enum Direction: Sendable { case left, right, up, down }

    /// The index after a move in a grid of `count` cards laid out `columns` per row; stays put at
    /// the edges. A nil `current` selects the first card.
    public static func move(from current: Int?, count: Int, columns: Int, _ direction: Direction) -> Int? {
        guard count > 0 else { return nil }
        guard let current, (0..<count).contains(current) else { return 0 }
        let columns = max(1, columns)
        switch direction {
        case .left: return max(current - 1, 0)
        case .right: return min(current + 1, count - 1)
        case .up: return current - columns >= 0 ? current - columns : current
        case .down: return current + columns < count ? current + columns : current
        }
    }
}

/// One annunciator lamp: a calm status cell (spec 7.1, "annunciator" as a quiet status grid).
public struct AnnunciatorLamp: Sendable, Identifiable, Equatable {
    public let id: String
    public let label: String
    /// `nil` while unlit; `.caution` or `.warning` while lit (a lit informational lamp is `.normal`).
    public let level: MetricState?
    /// The leaves it is computed from; a lamp none of whose sources are in the catalogue is left out.
    public let sources: [MetricID]

    public var isLit: Bool { level != nil }

    /// Every leaf any lamp reads.
    public static let sourceIDs: [MetricID] = [
        "battery.percent", "battery.isCharging", "thermal.state", "memory.pressureLevel", "network.vpn",
        "audio.input.inUse", "camera.inUse", "power.lowPowerMode", "power.assertions",
    ]

    /// The lamps for the readings `reading` returns and the leaves `available` says exist.
    public static func lamps(reading: (MetricID) -> MetricReading?, available: (MetricID) -> Bool) -> [AnnunciatorLamp] {
        func lamp(_ id: String, _ label: String, _ sources: [MetricID], _ compute: () -> MetricState?) -> AnnunciatorLamp? {
            guard sources.contains(where: available) else { return nil }
            return AnnunciatorLamp(id: id, label: label, level: compute(), sources: sources)
        }
        func truthy(_ id: MetricID) -> Bool { reading(id).map { MetricPresentation.isTruthy($0.value) } ?? false }

        return [
            lamp("lowBatt", "Low battery", ["battery.percent", "battery.isCharging"]) {
                guard let percent = reading("battery.percent")?.value.number, !truthy("battery.isCharging") else { return nil }
                return percent <= 10 ? .warning : percent <= 20 ? .caution : nil
            },
            lamp("thermal", "Thermal", ["thermal.state"]) {
                guard let value = reading("thermal.state")?.value else { return nil }
                return level(of: value, words: [("critical", .warning), ("serious", .warning), ("fair", .caution)],
                             numbers: [(2, .warning), (1, .caution)])
            },
            lamp("memPress", "Memory pressure", ["memory.pressureLevel"]) {
                guard let value = reading("memory.pressureLevel")?.value else { return nil }
                return level(of: value, words: [("critical", .warning), ("urgent", .warning), ("warn", .caution)],
                             numbers: [(4, .warning), (2, .caution)])
            },
            lamp("vpn", "VPN", ["network.vpn"]) { truthy("network.vpn") ? .normal : nil },
            lamp("micLive", "Microphone in use", ["audio.input.inUse"]) { truthy("audio.input.inUse") ? .caution : nil },
            lamp("camLive", "Camera in use", ["camera.inUse"]) { truthy("camera.inUse") ? .caution : nil },
            lamp("lowPwr", "Low Power Mode", ["power.lowPowerMode"]) { truthy("power.lowPowerMode") ? .caution : nil },
            lamp("awake", "Kept awake", ["power.assertions"]) { truthy("power.assertions") ? .normal : nil },
        ].compactMap { $0 }
    }

    private static func level(of value: MetricValue, words: [(String, MetricState)],
                              numbers: [(Double, MetricState)]) -> MetricState? {
        switch value {
        case .text(let s):
            let lower = s.lowercased()
            return words.first { lower.contains($0.0) }?.1
        case .number(let n):
            return numbers.first { n >= $0.0 }?.1
        case .flag(let on):
            return on ? .caution : nil
        case .vector:
            return nil
        }
    }
}
