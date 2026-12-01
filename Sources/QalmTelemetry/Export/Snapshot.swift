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

/// A JSON value as the schema writes it: a number, a list of numbers, text or a boolean.
public enum SnapshotValue: Codable, Equatable, Sendable {
    case number(Double)
    case vector([Double])
    case text(String)
    case flag(Bool)

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .flag(v); return }
        if let v = try? c.decode(Double.self) { self = .number(v); return }
        if let v = try? c.decode([Double].self) { self = .vector(v); return }
        self = .text(try c.decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .number(let v): try c.encode(v)
        case .vector(let v): try c.encode(v)
        case .text(let v): try c.encode(v)
        case .flag(let v): try c.encode(v)
        }
    }

    /// Converts a hub value; non-finite numbers cannot be JSON, so they become text.
    public init(_ value: MetricValue) {
        switch value {
        case .number(let v): self = v.isFinite ? .number(v) : .text("n/a")
        case .vector(let v): self = .vector(v.filter(\.isFinite))
        case .text(let v): self = .text(v)
        case .flag(let v): self = .flag(v)
        }
    }
}

/// The document of spec 7.5. Schema name `qalm.snapshot/1` (the spec's `avionics.snapshot/1`,
/// renamed with the product).
public struct SnapshotDocument: Codable, Equatable, Sendable {
    public static let schema = "qalm.snapshot/1"

    public struct Host: Codable, Equatable, Sendable {
        public var model: String?
        public var chip: String?
        public var os: String?
        public var build: String?
    }

    public struct Source: Codable, Equatable, Sendable {
        /// `P`, `U` or `X` (spec 7.3).
        public var `class`: String
        public var detail: String
    }

    public struct History: Codable, Equatable, Sendable {
        public var stepSeconds: Double
        public var values: [Double]
    }

    public struct Metric: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var category: String
        public var value: SnapshotValue
        public var unit: String
        public var state: String
        public var quality: String
        public var source: Source
        public var sampledAt: String
        public var history: History?
    }

    public var schema: String
    public var takenAt: String
    public var host: Host
    public var metrics: [Metric]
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

public enum SnapshotBuilder {
    /// Builds the document and its table rows from fresh readings.
    ///
    /// Identifying metrics (`isIdentifying`) are left out unless the option says otherwise.
    @MainActor public static func build(readings: [MetricReading], hub: any SensorHubProviding,
                                        options: SnapshotOptions, takenAt: Date) -> SnapshotResult {
        let latestByID = Dictionary(readings.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let host = SnapshotDocument.Host(
            model: latestByID["system.model"]?.value.text, chip: latestByID["system.chip"]?.value.text,
            os: latestByID["system.osVersion"]?.value.text, build: latestByID["system.build"]?.value.text)

        let categoryOrder = Dictionary(uniqueKeysWithValues: MetricCategory.allCases.enumerated().map { ($1, $0) })
        var entries: [(descriptor: MetricDescriptor, reading: MetricReading)] = []
        for reading in latestByID.values {
            guard let descriptor = hub.descriptor(reading.id) else { continue }
            if descriptor.isIdentifying && !options.includeIdentifiers { continue }
            if MetricTaxonomy.leaf(descriptor.id)?.status == .notAvailable { continue }
            entries.append((descriptor, reading))
        }
        entries.sort {
            let a = categoryOrder[$0.descriptor.category] ?? 0, b = categoryOrder[$1.descriptor.category] ?? 0
            return a != b ? a < b : $0.descriptor.id < $1.descriptor.id
        }

        var metrics: [SnapshotDocument.Metric] = []
        var rows: [SnapshotRow] = []
        for (descriptor, reading) in entries {
            let state = MetricPresentation.state(reading, descriptor: descriptor)
            let source = SnapshotDocument.Source(class: SourceClass(descriptor.source).rawValue,
                                                 detail: descriptor.source.detail)
            var history: SnapshotDocument.History?
            if options.includeHistory, descriptor.keepsHistory {
                history = historyBlock(hub.history(descriptor.id), takenAt: takenAt)
            }
            metrics.append(.init(
                id: descriptor.id.rawValue, title: descriptor.title, category: descriptor.category.rawValue,
                value: SnapshotValue(reading.value), unit: descriptor.unit.symbol, state: state.rawValue,
                quality: quality(reading.quality), source: source, sampledAt: iso(reading.date, fractional: true),
                history: history))
            rows.append(SnapshotRow(
                category: descriptor.category, metric: descriptor.title,
                value: valueText(reading, descriptor: descriptor), unit: descriptor.unit.symbol,
                state: state.word, source: "\(source.class) \(descriptor.source.detail)"))
        }
        let document = SnapshotDocument(schema: SnapshotDocument.schema, takenAt: iso(takenAt, fractional: false),
                                        host: host, metrics: metrics)
        return SnapshotResult(document: document, rows: rows)
    }

    /// The value column without its unit (the unit has its own column).
    static func valueText(_ reading: MetricReading, descriptor: MetricDescriptor) -> String {
        switch reading.value {
        case .number(let v):
            let full = HUDFormat.value(v, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits,
                                       signed: MetricPresentation.isSigned(descriptor))
            return full.components(separatedBy: HUDFormat.thinSpace).first ?? full
        case .vector(let values):
            return values.map { String(format: "%.\(max(0, descriptor.fractionDigits))f", $0) }.joined(separator: ", ")
        case .flag(let on): return on ? "ON" : "OFF"
        case .text(let s): return s
        }
    }

    static func quality(_ q: MetricReading.Quality) -> String {
        switch q {
        case .measured: "measured"
        case .estimated: "estimated"
        case .stale: "stale"
        }
    }

    /// Last ten minutes as a regular series: the step is the median gap between samples, whole
    /// seconds from 1 up (the hub keeps 1 Hz history).
    static func historyBlock(_ samples: [MetricSample], takenAt: Date) -> SnapshotDocument.History? {
        let cutoff = takenAt.addingTimeInterval(-MetricModel.window)
        let recent = samples.filter { $0.date >= cutoff && $0.value.isFinite }
        guard !recent.isEmpty else { return nil }
        var step = 1.0
        if recent.count > 1 {
            let gaps = zip(recent, recent.dropFirst()).map { $1.date.timeIntervalSince($0.date) }.sorted()
            step = max(1, gaps[gaps.count / 2].rounded())
        }
        return .init(stepSeconds: step, values: recent.map(\.value))
    }

    static func iso(_ date: Date, fractional: Bool) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

public enum SnapshotRenderer {
    public static func json(_ document: SnapshotDocument) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(document), as: UTF8.self)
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
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(metric), as: UTF8.self)
    }
}
