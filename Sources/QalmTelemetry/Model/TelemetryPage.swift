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

    /// The SoC rails of the power-flow diagram, in drawing order (spec 4.1).
    public static let powerRails: [MetricID] = [
        "cpu.power.p", "cpu.power.e", "gpu.power", "soc.power.dram", "soc.power.display", "soc.power.ane", "soc.power.other",
    ]

    /// Everything the Overview draws (spec 5.2 subscription list), filtered by the catalogue
    /// at use. The selectable subset, in reading order, is `heroIDs(for: .overview)`.
    public static let overviewIDs: [MetricID] = [
        "power.systemIn", "power.systemLoad", "battery.power", "battery.percent", "battery.timeRemaining",
        "battery.isCharging", "power.source", "power.adapter.name", "power.adapter.watts", "power.adapter.contract",
        "power.adapterLoss",
    ] + powerRails + [
        "cpu.load.total", "cpu.load.perCore", "cpu.coreMap", "cpu.frequency.p", "gpu.utilization", "gpu.renderer",
        "gpu.tiler", "memory.pressure", "memory.app", "memory.wired", "memory.compressed", "memory.cached", "memory.free",
        "memory.swapUsed", "thermal.soc.max", "thermal.pressure", "thermal.state", "thermal.cooling",
        "network.down", "network.up",
    ]

    // MARK: Heroes (spec 5.2)

    /// The power-flow selectables shared by the Overview and Battery & power, in reading order.
    static let flowIDs: [MetricID] = ["power.systemIn", "power.adapterLoss", "battery.percent", "battery.power", "power.systemLoad"]

    /// The metrics a page's hero instruments let you select, in reading order. They lead the
    /// reticle order, and on a data page the ones of the page's own category are not repeated
    /// as tiles (`claimed(by:)`).
    public static func heroIDs(for page: TelemetryPage) -> [MetricID] {
        guard let category = page.category else { return flowIDs + powerRails + overviewGauges + overviewNetwork }
        switch category {
        case .power:
            return flowIDs + powerRails + [
                "battery.cellVoltages", "battery.cellImbalance", "battery.voltage", "battery.amperage",
                "battery.health", "battery.cycles", "battery.maxCapacity", "battery.rawCharge", "battery.dailySoc",
                "thermal.battery", "battery.chargeLimit", "battery.notChargingReason",
            ]
        case .thermal:
            return ["thermal.soc.max", "thermal.soc.avg", "thermal.vrm", "thermal.ssd", "thermal.wifi", "thermal.battery",
                    "thermal.ambient", "thermal.pressure", "thermal.state", "thermal.cooling", "thermal.soc.sensors"]
        case .compute:
            return ["cpu.load.perCore", "thermal.pCluster", "thermal.eCluster", "thermal.gpu", "soc.power.ane",
                    "soc.power.display", "soc.power.dram",
                    "cpu.load.pCluster", "cpu.frequency.p", "cpu.power.p",
                    "cpu.load.eCluster", "cpu.frequency.e", "cpu.power.e",
                    "gpu.utilization", "gpu.frequency", "gpu.power", "cpu.top"]
        case .memory:
            return ["memory.app", "memory.wired", "memory.compressed", "memory.cached", "memory.free", "memory.total",
                    "memory.pressure", "memory.pressureLevel", "memory.swapUsed", "memory.swapTotal"]
        case .storage:
            return ["storage.total", "storage.available", "storage.availableImportant", "storage.read", "storage.write",
                    "storage.latency", "storage.totalRead", "storage.totalWritten"]
        case .connectivity:
            return ["network.down", "network.up", "network.totalDown", "network.totalUp", "wifi.rssi", "wifi.noise",
                    "wifi.snr", "wifi.phyMode", "wifi.band", "wifi.channel", "wifi.width", "wifi.txRate", "wifi.security"]
        case .display:
            return ["display.nits", "display.nitsCap", "display.brightness", "display.ambientLux", "display.edrHeadroom",
                    "display.edrPotential", "display.autoBrightness", "display.trueTone", "display.nightShift"]
        case .input:
            return ["lid.angle", "lid.closed", "keyboard.backlight", "keyboard.backlightAuto"]
        case .system:
            return ["system.uptime", "system.awakeTime", "system.sleepLog"]
        case .security:
            return securityChecklist
        case .peripherals:
            return ["bluetooth.connectEvents"]
        case .audioCapture:
            return ["audio.output.volume", "audio.output.volumeDB", "audio.output.muted",
                    "audio.input.gain", "audio.input.gainDB", "audio.input.muted", "audio.clients"]
        }
    }

    /// The posture rows of the Security checklist (spec 5.2).
    public static let securityChecklist: [MetricID] = [
        "security.sip", "security.fileVault", "security.gatekeeper", "security.firewall", "security.firewallStealth",
        "security.xprotectVersion", "security.secureBoot", "security.timeMachine",
    ]

    /// Metrics of other categories a page's hero needs. Appended to the page's subscription,
    /// never to its sections or its reticle order (0A's one-home-page rule is about listing).
    public static func heroExtras(for page: TelemetryPage) -> [MetricID] {
        switch page.category {
        case .power?: powerRails + ["thermal.battery"]
        case .compute?: ["thermal.pCluster", "thermal.eCluster", "thermal.gpu"]
        default: []
        }
    }

    /// The leaves of a data page that its hero draws, so they are not repeated as tiles. Only
    /// leaves whose home is that page; empty for the Overview.
    public static func claimed(by page: TelemetryPage) -> Set<MetricID> {
        guard page.category != nil else { return [] }
        return Set(heroIDs(for: page).filter { self.page(of: $0) == page })
    }

    /// Sidebar glance metrics (spec 3.2), one per page that has a free one. All are background
    /// history metrics, so their trend is already in the hub.
    public static let glanceIDs: [TelemetryPage: MetricID] = [
        .category(.power): "power.systemLoad", .category(.thermal): "thermal.soc.max",
        .category(.compute): "cpu.load.total", .category(.memory): "memory.pressure",
        .category(.storage): "storage.write", .category(.connectivity): "network.down",
        .category(.display): "display.brightness",
    ]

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
