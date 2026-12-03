import Foundation
import QalmCore

// Snapshot export (spec 7.5): a JSON document and a Markdown table of the same readings. Nothing
// is uploaded; the caller writes the pasteboard or the file the user chose.

public enum SnapshotFormat: String, Sendable, CaseIterable, Identifiable {
    case json, markdown
    public var id: String { rawValue }
    public var title: String { self == .json ? "JSON" : "Markdown" }
    public var fileExtension: String { self == .json ? "json" : "md" }
}

public enum SnapshotScope: String, Sendable, CaseIterable, Identifiable {
    case currentPage, allPages
    public var id: String { rawValue }
    public var title: String { self == .currentPage ? "Current page" : "All pages" }
}

public struct SnapshotOptions: Sendable, Equatable {
    public var format: SnapshotFormat = .json
    public var scope: SnapshotScope = .currentPage
    /// "Include history (10 min)".
    public var includeHistory = false
    /// "Include identifiers": serials, SSID, BSSID, addresses, device names. Off by default.
    public var includeIdentifiers = false

    public init(format: SnapshotFormat = .json, scope: SnapshotScope = .currentPage,
                includeHistory: Bool = false, includeIdentifiers: Bool = false) {
        self.format = format
        self.scope = scope
        self.includeHistory = includeHistory
        self.includeIdentifiers = includeIdentifiers
    }
}

/// One printed row of the Markdown table.
public struct SnapshotRow: Sendable, Equatable {
    public var category: MetricCategory
    public var metric: String
    public var value: String
    public var unit: String
    public var state: String
    public var source: String
}

public struct SnapshotResult: Sendable, Equatable {
    public var document: SnapshotDocument
    public var rows: [SnapshotRow]
}

/// The export's document and Markdown rows. The document comes from Core's `SnapshotEncoder`,
/// the same encoder `read_telemetry` uses, so both produce the same JSON for the same readings.
public enum SnapshotBuilder {
    /// Builds the document and its table rows from fresh readings.
    ///
    /// Identifying metrics (`isIdentifying`) are left out unless the option says otherwise.
    @MainActor public static func build(readings: [MetricReading], hub: any SensorHubProviding,
                                        options: SnapshotOptions, takenAt: Date) -> SnapshotResult {
        let entries = SnapshotEncoder.entries(readings: readings, descriptor: { hub.descriptor($0) },
                                              includeIdentifiers: options.includeIdentifiers)
        var metrics: [SnapshotDocument.Metric] = []
        var rows: [SnapshotRow] = []
        for entry in entries {
            let descriptor = entry.descriptor
            let history = options.includeHistory && descriptor.keepsHistory ? hub.history(descriptor.id) : nil
            let metric = SnapshotEncoder.metric(entry, history: history, takenAt: takenAt)
            metrics.append(metric)
            rows.append(SnapshotRow(
                category: descriptor.category, metric: descriptor.title,
                value: valueText(entry.reading, descriptor: descriptor), unit: descriptor.unit.symbol,
                state: descriptor.state(of: entry.reading.value).word,
                source: "\(metric.source.class) \(descriptor.source.detail)"))
        }
        let document = SnapshotDocument(takenAt: SnapshotEncoder.iso(takenAt, fractional: false),
                                        host: SnapshotEncoder.host(readings: readings), metrics: metrics)
        return SnapshotResult(document: document, rows: rows)
    }

    /// The value column without its unit (the unit has its own column).
    static func valueText(_ reading: MetricReading, descriptor: MetricDescriptor) -> String {
        switch reading.value {
        case .number(let v):
            let full = TelemetryFormat.value(v, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits,
                                       signed: MetricPresentation.isSigned(descriptor))
            return full.components(separatedBy: HUDFormat.thinSpace).first ?? full
        case .vector(let values):
            return values.map { String(format: "%.\(max(0, descriptor.fractionDigits))f", $0) }.joined(separator: ", ")
        case .flag(let on): return on ? "ON" : "OFF"
        case .text(let s): return s
        }
    }
}

public enum SnapshotRenderer {
    public static func json(_ document: SnapshotDocument) throws -> String {
        try SnapshotEncoder.json(document)
    }

    /// One `##` section per category and a table `| Metric | Value | Unit | State | Source |`.
    public static func markdown(_ result: SnapshotResult) -> String {
        var lines = ["# qalm snapshot", "", "Taken \(result.document.takenAt)", ""]
        let host = result.document.host
        let hostText = [host.model, host.chip, host.os.map { "macOS \($0)" }, host.build.map { "(\($0))" }]
            .compactMap { $0 }.joined(separator: " ")
        if !hostText.isEmpty { lines += [hostText, ""] }
        for category in MetricCategory.allCases {
            let rows = result.rows.filter { $0.category == category }
            guard !rows.isEmpty else { continue }
            lines += ["## \(category.title)", "", "| Metric | Value | Unit | State | Source |", "| --- | --- | --- | --- | --- |"]
            for row in rows {
                let cells = [row.metric, row.value, row.unit, row.state, row.source].map(cell)
                lines.append("| " + cells.joined(separator: " | ") + " |")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Table cells cannot hold a pipe or a line break.
    static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    public static func render(_ result: SnapshotResult, format: SnapshotFormat) throws -> String {
        switch format {
        case .json: try json(result.document)
        case .markdown: markdown(result)
        }
    }

    /// `qalm-snapshot-20261201-140251.json`, in the given time zone (local by default).
    public static func fileName(format: SnapshotFormat, date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "qalm-snapshot-\(formatter.string(from: date)).\(format.fileExtension)"
    }
}

/// Takes the readings export needs. Export calls `snapshot(_:)` once, so slow metrics are fresh.
@MainActor public struct SnapshotService {
    let hub: any SensorHubProviding
    let now: @MainActor () -> Date

    public init(hub: any SensorHubProviding, now: @escaping @MainActor () -> Date = { Date() }) {
        self.hub = hub
        self.now = now
    }

    public func make(page: TelemetryPage, options: SnapshotOptions) async -> SnapshotResult {
        let categories = options.scope == .allPages ? Set(MetricCategory.allCases) : page.snapshotCategories
        let readings = await hub.snapshot(categories)
        return SnapshotBuilder.build(readings: readings, hub: hub, options: options, takenAt: now())
    }

    /// One reading as JSON, for "Copy JSON" in the inspector.
    public func readingJSON(_ id: MetricID) throws -> String? {
        guard let reading = hub.latest(id) else { return nil }
        let result = SnapshotBuilder.build(readings: [reading], hub: hub,
                                           options: SnapshotOptions(includeIdentifiers: true), takenAt: now())
        guard let metric = result.document.metrics.first else { return nil }
        return try SnapshotEncoder.json(metric)
    }
}
