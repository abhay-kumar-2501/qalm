import Foundation
import QalmCore

/// One entry of the dashboard's page rail (spec 7.1, 7.2): the Overview view plus one page per
/// data category, thirteen in all.
public enum TelemetryPage: Hashable, Sendable, Identifiable {
    case overview
    case category(MetricCategory)

    public var id: String { code }

    /// Rail order of spec 7.2.
    public static let all: [TelemetryPage] = [
        .overview, .category(.power), .category(.thermal), .category(.compute), .category(.memory),
        .category(.storage), .category(.connectivity), .category(.peripherals), .category(.display),
        .category(.audioCapture), .category(.input), .category(.system), .category(.security),
    ]

    /// The data pages only (Overview is a view, 0A).
    public static let dataPages: [TelemetryPage] = all.filter { $0.category != nil }

    public var category: MetricCategory? {
        if case .category(let c) = self { c } else { nil }
    }

    /// `PFD`, `ELEC`, `TEMP` ...
    public var code: String { category?.pageCode ?? "PFD" }

    public var title: String { category?.title ?? "Overview" }

    /// The categories whose metrics a snapshot of this page covers.
    public var snapshotCategories: Set<MetricCategory> {
        switch self {
        case .overview: [.power, .thermal, .compute, .memory, .connectivity]
        case .category(let c): [c]
        }
    }
}

/// Which leaves live on which page (spec 0A: "each leaf has exactly one home page").
///
/// The layout is the taxonomy itself: every leaf of `MetricTaxonomy` that is not "N, not
/// available" sits in the section of its sub-branch on the page of its category. Leaves in the
/// live catalogue that the taxonomy does not know are appended to their category's page in an
/// "Other" section, so nothing a probe declares can go missing.
public enum TelemetryLayout {
    public struct Section: Sendable, Equatable, Identifiable {
        public let title: String
        public let ids: [MetricID]
        public var id: String { title }
    }

    /// The sections of a data page, in taxonomy order. Never contains an N leaf.
    public static func sections(for category: MetricCategory) -> [Section] {
        var order: [String] = []
        var byBranch: [String: [MetricID]] = [:]
        for leaf in MetricTaxonomy.leaves(in: category) where leaf.status != .notAvailable {
            if byBranch[leaf.subBranch] == nil { order.append(leaf.subBranch) }
            byBranch[leaf.subBranch, default: []].append(leaf.id)
        }
        return order.map { Section(title: $0, ids: byBranch[$0] ?? []) }
    }

    /// Every placement: leaf to the pages that list it. Spec 0A needs exactly one each.
    public static var placements: [MetricID: [TelemetryPage]] {
        var result: [MetricID: [TelemetryPage]] = [:]
        for page in TelemetryPage.dataPages {
            guard let category = page.category else { continue }
            for section in sections(for: category) {
                for id in section.ids { result[id, default: []].append(page) }
            }
        }
        return result
    }

    /// The page that lists `id`, or `nil` for N leaves and unknown IDs.
    public static func page(of id: MetricID) -> TelemetryPage? {
        guard let leaf = MetricTaxonomy.leaf(id), leaf.status != .notAvailable else { return nil }
        return .category(leaf.category)
    }

    // MARK: Overview (a view: it references leaves and adds none)

    public static let overviewPower: MetricID = "power.systemLoad"
    public static let overviewBalance: MetricID = "battery.power"
    public static let overviewBattery: MetricID = "battery.percent"
    public static let overviewGauges: [MetricID] = ["cpu.load.total", "gpu.utilization", "memory.pressure", "thermal.soc.max"]
    public static let overviewNetwork: [MetricID] = ["network.down", "network.up"]

    /// Everything the Overview draws, in reticle order.
    public static var overviewIDs: [MetricID] {
        [overviewPower, overviewBalance, overviewBattery] + overviewGauges + overviewNetwork
    }

    /// The metrics the header strip shows (spec 7.1: host, uptime and the `SYS` state chip, which
    /// is the status grid's worst lamp), subscribed at `live`.
    public static let headerIDs: [MetricID] = [
        "system.model", "system.chip", "system.osVersion", "system.build", "system.uptime",
    ] + AnnunciatorLamp.sourceIDs

    /// Metrics worth 4 Hz while their page is open (spec 7.6: "that page's fast metrics").
    public static let fastIDs: Set<MetricID> = [
        "cpu.load.total", "cpu.load.perCore", "cpu.load.pCluster", "cpu.load.eCluster", "gpu.utilization",
    ]
}
