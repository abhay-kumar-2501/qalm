import Foundation

// The snapshot schema of spec 7.5 (`qalm.snapshot/1`) and its one encoder, shared by the
// dashboard's export (QalmTelemetry) and Claude's `read_telemetry` tool (QalmClaude), so the two
// produce the same JSON for the same readings.

/// The source classes of spec 4.5 and 7.3: P public (APIs and command-line tools), U undocumented
/// keys, X private frameworks. A different axis from the V/U/N status of 0A.
public enum MetricSourceClass: String, Sendable, Equatable {
    case publicAPI = "P"
    case undocumented = "U"
    case privateFramework = "X"

    public init(_ source: MetricSource) {
        switch source {
        case .publicAPI, .commandLine, .derived: self = .publicAPI
        case .undocumentedKey: self = .undocumented
        case .privateFramework: self = .privateFramework
        }
    }
}

public extension MetricDescriptor {
    /// State of a value: a number against the thresholds, a vector by its worst element, text and
    /// flags normal.
    func state(of value: MetricValue) -> MetricState {
        switch value {
        case .number(let v): state(for: v)
        case .vector(let values): values.map(state(for:)).max() ?? .normal
        case .text, .flag: .normal
        }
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

        public init(model: String? = nil, chip: String? = nil, os: String? = nil, build: String? = nil) {
            self.model = model
            self.chip = chip
            self.os = os
            self.build = build
        }
    }

    public struct Source: Codable, Equatable, Sendable {
        /// `P`, `U` or `X` (spec 7.3).
        public var `class`: String
        public var detail: String

        public init(class: String, detail: String) {
            self.class = `class`
            self.detail = detail
        }
    }

    public struct History: Codable, Equatable, Sendable {
        public var stepSeconds: Double
        public var values: [Double]

        public init(stepSeconds: Double, values: [Double]) {
            self.stepSeconds = stepSeconds
            self.values = values
        }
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

        public init(id: String, title: String, category: String, value: SnapshotValue, unit: String, state: String,
                    quality: String, source: Source, sampledAt: String, history: History? = nil) {
            self.id = id
            self.title = title
            self.category = category
            self.value = value
            self.unit = unit
            self.state = state
            self.quality = quality
            self.source = source
            self.sampledAt = sampledAt
            self.history = history
        }
    }

    public var schema: String
    public var takenAt: String
    public var host: Host
    public var metrics: [Metric]
    /// Set only by a reader that had to cut the list (`read_telemetry`'s size limit); absent from
    /// the JSON otherwise, so the export never carries it.
    public var truncated: Bool?
    /// A short remark for a reader, e.g. "No readings were available". Absent unless set.
    public var note: String?

    public init(schema: String = SnapshotDocument.schema, takenAt: String, host: Host, metrics: [Metric],
                truncated: Bool? = nil, note: String? = nil) {
        self.schema = schema
        self.takenAt = takenAt
        self.host = host
        self.metrics = metrics
        self.truncated = truncated
        self.note = note
    }
}

/// Builds and encodes `SnapshotDocument`s. Pure apart from the descriptor and history lookups.
public enum SnapshotEncoder {
    /// One metric of a snapshot with what describes it.
    public struct Entry: Sendable {
        public var descriptor: MetricDescriptor
        public var reading: MetricReading
    }

    /// The readings a snapshot lists, in category then ID order: one per metric (the last wins),
    /// only metrics with a descriptor, never a leaf the taxonomy marks not available, and no
    /// identifying metric unless `includeIdentifiers`.
    public static func entries(readings: [MetricReading], descriptor: (MetricID) -> MetricDescriptor?,
                               includeIdentifiers: Bool) -> [Entry] {
        let latestByID = Dictionary(readings.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let categoryOrder = Dictionary(uniqueKeysWithValues: MetricCategory.allCases.enumerated().map { ($1, $0) })
        var entries: [Entry] = []
        for reading in latestByID.values {
            guard let d = descriptor(reading.id) else { continue }
            if d.isIdentifying && !includeIdentifiers { continue }
            if MetricTaxonomy.leaf(d.id)?.status == .notAvailable { continue }
            entries.append(Entry(descriptor: d, reading: reading))
        }
        entries.sort {
            let a = categoryOrder[$0.descriptor.category] ?? 0, b = categoryOrder[$1.descriptor.category] ?? 0
            return a != b ? a < b : $0.descriptor.id < $1.descriptor.id
        }
        return entries
    }

    /// The `host` block, from the identity readings when the snapshot holds them.
    public static func host(readings: [MetricReading]) -> SnapshotDocument.Host {
        func text(_ id: MetricID) -> String? { readings.last { $0.id == id }?.value.text }
        return SnapshotDocument.Host(model: text("system.model"), chip: text("system.chip"),
                                     os: text("system.osVersion"), build: text("system.build"))
    }

    /// One metric object of the schema. `history` is the metric's ring buffer, oldest first; nil
    /// leaves the block out.
    public static func metric(_ entry: Entry, history: [MetricSample]?, takenAt: Date) -> SnapshotDocument.Metric {
        let d = entry.descriptor, reading = entry.reading
        return SnapshotDocument.Metric(
            id: d.id.rawValue, title: d.title, category: d.category.rawValue, value: SnapshotValue(reading.value),
            unit: d.unit.symbol, state: d.state(of: reading.value).rawValue, quality: quality(reading.quality),
            source: .init(class: MetricSourceClass(d.source).rawValue, detail: d.source.detail),
            sampledAt: iso(reading.date, fractional: true),
            history: history.flatMap { historyBlock($0, takenAt: takenAt) })
    }

    /// The whole document. `history` is asked only for metrics that keep history, and only when
    /// it is given.
    public static func document(readings: [MetricReading], descriptor: (MetricID) -> MetricDescriptor?,
                                history: ((MetricID) -> [MetricSample])? = nil, includeIdentifiers: Bool,
                                takenAt: Date) -> SnapshotDocument {
        let metrics = entries(readings: readings, descriptor: descriptor, includeIdentifiers: includeIdentifiers).map { entry in
            metric(entry, history: entry.descriptor.keepsHistory ? history?(entry.descriptor.id) : nil, takenAt: takenAt)
        }
        return SnapshotDocument(takenAt: iso(takenAt, fractional: false), host: host(readings: readings), metrics: metrics)
    }

    /// The export's JSON text: pretty-printed, sorted keys, slashes unescaped.
    public static func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    public static func quality(_ q: MetricReading.Quality) -> String {
        switch q {
        case .measured: "measured"
        case .estimated: "estimated"
        case .stale: "stale"
        }
    }

    /// The last ten minutes as a regular series: the step is the median gap between samples,
    /// whole seconds from 1 up.
    public static func historyBlock(_ samples: [MetricSample], takenAt: Date) -> SnapshotDocument.History? {
        let cutoff = takenAt.addingTimeInterval(-MetricHistory.window)
        let recent = samples.filter { $0.date >= cutoff && $0.value.isFinite }
        guard !recent.isEmpty else { return nil }
        var step = 1.0
        if recent.count > 1 {
            let gaps = zip(recent, recent.dropFirst()).map { $1.date.timeIntervalSince($0.date) }.sorted()
            step = max(1, gaps[gaps.count / 2].rounded())
        }
        return .init(stepSeconds: step, values: recent.map(\.value))
    }

    public static func iso(_ date: Date, fractional: Bool) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
