import Foundation
import Observation
import QalmCore

/// What the live telemetry card shows, read from a `read_telemetry` result (the `qalm.snapshot/1`
/// JSON the tool returns). Pure: the card reads only what the tool returned, so identifying
/// metrics (which the tool leaves out) never appear.
struct TelemetryCardContent: Equatable {
    /// Tiles in the 3 x 2 grid.
    static let tileCount = 6
    /// Categories whose first numeric metric fills the grid after the non-normal ones.
    static let fallbackOrder: [MetricCategory] = [.power, .thermal, .compute, .memory, .storage, .connectivity]

    let document: SnapshotDocument
    let tiles: [SnapshotDocument.Metric]

    /// nil when the text is not a snapshot document.
    init?(resultText: String) {
        guard let data = resultText.data(using: .utf8),
              let document = try? JSONDecoder().decode(SnapshotDocument.self, from: data),
              document.schema == SnapshotDocument.schema else { return nil }
        self.init(document: document)
    }

    init(document: SnapshotDocument) {
        self.document = document
        tiles = Self.tiles(from: document)
    }

    var metricCount: Int { document.metrics.count }
    var isTruncated: Bool { document.truncated == true }

    /// Tile priority (spec 3.4): one numeric metric with a non-normal state per category, worst
    /// first; then the first numeric metric of power, thermal, compute, memory, storage and
    /// connectivity; the first six that exist.
    static func tiles(from document: SnapshotDocument) -> [SnapshotDocument.Metric] {
        let numeric = document.metrics.filter { $0.numericValue != nil }
        let order = Dictionary(uniqueKeysWithValues: MetricCategory.allCases.enumerated().map { ($1.rawValue, $0) })
        var worstPerCategory: [String: SnapshotDocument.Metric] = [:]
        for metric in numeric where metric.metricState != .normal {
            if let current = worstPerCategory[metric.category], current.metricState >= metric.metricState { continue }
            worstPerCategory[metric.category] = metric
        }
        var chosen = worstPerCategory.values.sorted {
            if $0.metricState != $1.metricState { return $0.metricState > $1.metricState }
            return (order[$0.category] ?? .max) < (order[$1.category] ?? .max)
        }
        for category in fallbackOrder {
            guard let first = numeric.first(where: { $0.category == category.rawValue }),
                  !chosen.contains(where: { $0.id == first.id }) else { continue }
            chosen.append(first)
        }
        return Array(chosen.prefix(tileCount))
    }

    /// "Snapshot · 14:02:11 · 86 metrics · MacBook Air, M4".
    func caption(timeZone: TimeZone = .current) -> String {
        var parts = ["Snapshot"]
        if let date = Self.date(document.takenAt) {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss"
            formatter.timeZone = timeZone
            parts.append(formatter.string(from: date))
        }
        parts.append("\(metricCount) metric\(metricCount == 1 ? "" : "s")")
        let host = [document.host.model, document.host.chip].compactMap { $0 }.filter { !$0.isEmpty }
        if !host.isEmpty { parts.append(host.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    /// Every metric grouped by category title, in category order ("Show all").
    var groups: [(title: String, metrics: [SnapshotDocument.Metric])] {
        MetricCategory.allCases.compactMap { category in
            let metrics = document.metrics.filter { $0.category == category.rawValue }
            return metrics.isEmpty ? nil : (category.title, metrics)
        }
    }

    static func date(_ iso: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: iso) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: iso)
    }

    /// A number as a tile shows it: whole above 100 or for integral values, else one decimal.
    static func format(_ value: Double) -> String {
        if value.rounded() == value || abs(value) >= 100 { return String(format: "%.0f", value) }
        return String(format: "%.1f", value)
    }

    /// "58 °C" / "82%" / "3.1 GB".
    static func valueText(_ metric: SnapshotDocument.Metric) -> String {
        let number: String
        switch metric.value {
        case .number(let v): number = format(v)
        case .vector(let values): number = values.map(format).joined(separator: " ")
        case .text(let text): number = text
        case .flag(let flag): number = flag ? "On" : "Off"
        }
        return withUnit(number, metric.unit)
    }

    static func withUnit(_ number: String, _ unit: String) -> String {
        if unit.isEmpty { return number }
        return unit == "%" ? number + "%" : number + " " + unit
    }

    /// "now 58 °C ▼ 3": the live value and its change since the snapshot.
    static func liveText(now value: Double, snapshot: Double?, unit: String) -> String {
        var text = "now " + withUnit(format(value), unit)
        if let snapshot {
            let delta = value - snapshot
            let shown = format(abs(delta))
            if shown != "0" && shown != "0.0" { text += " \(delta > 0 ? "▲" : "▼") \(shown)" }
        }
        return text
    }
}

extension SnapshotDocument.Metric {
    var numericValue: Double? { if case .number(let v) = value { v } else { nil } }
    var metricState: MetricState { MetricState(rawValue: state) ?? .normal }
}

/// Holds the one live subscription the chat may run for telemetry (spec 3.4): only the newest
/// telemetry card, only while it is on screen, the panel is visible and the screen is awake. Any
/// change re-evaluates; when the conditions fail the token is cancelled at once.
@Observable @MainActor final class TelemetryLiveLink {
    /// Latest live values by metric id, for the card that holds the subscription.
    private(set) var values: [String: Double] = [:]
    /// Tool call id of the card holding the subscription, nil when none does.
    private(set) var activeCardID: String?

    @ObservationIgnored private let sensors: any SensorHubProviding
    @ObservationIgnored private let power: any PowerStateProviding
    @ObservationIgnored private var token: ObservationToken?
    @ObservationIgnored private var powerToken: ObservationToken?
    @ObservationIgnored private var newestCardID: String?
    @ObservationIgnored private var onScreen: [String: Set<String>] = [:]
    @ObservationIgnored private(set) var panelVisible = false

    init(sensors: any SensorHubProviding, power: any PowerStateProviding) {
        self.sensors = sensors
        self.power = power
    }

    /// The panel showed or closed. The power observer lives only while the panel is visible.
    func setPanelVisible(_ visible: Bool) {
        guard visible != panelVisible else { return }
        panelVisible = visible
        if visible {
            powerToken = power.observe { [weak self] in self?.reevaluate() }
        } else {
            powerToken?.cancel()
            powerToken = nil
        }
        reevaluate()
    }

    /// The newest telemetry card in the conversation (nil after a new chat).
    func setNewest(_ cardID: String?) {
        newestCardID = cardID
        reevaluate()
    }

    func isNewest(_ cardID: String) -> Bool { newestCardID == cardID }

    func cardAppeared(_ cardID: String, metricIDs: [String]) {
        onScreen[cardID] = Set(metricIDs)
        reevaluate()
    }

    func cardDisappeared(_ cardID: String) {
        onScreen[cardID] = nil
        reevaluate()
    }

    private func reevaluate() {
        var wanted: String?
        if panelVisible, !power.isScreenAsleepOrLocked, let newest = newestCardID,
           let ids = onScreen[newest], !ids.isEmpty {
            wanted = newest
        }
        guard wanted != activeCardID else { return }
        token?.cancel()
        token = nil
        values = [:]
        activeCardID = wanted
        guard let wanted, let ids = onScreen[wanted] else { return }
        let metricIDs = Set(ids.map { MetricID(rawValue: $0) })
        for id in metricIDs {
            if let number = sensors.latest(id)?.value.number { values[id.rawValue] = number }
        }
        token = sensors.subscribe(metricIDs, demand: .live) { [weak self] readings in
            guard let self, self.activeCardID == wanted else { return }
            for reading in readings {
                if let number = reading.value.number { self.values[reading.id.rawValue] = number }
            }
        }
    }

    /// Drops the subscription (feature stop).
    func cancel() {
        setPanelVisible(false)
        onScreen = [:]
        newestCardID = nil
        reevaluate()
    }
}
