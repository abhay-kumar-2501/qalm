import Foundation
import QalmCore

// `read_telemetry` (spec 10.8): turns the telemetry into answers ("why is it warm?", "what is
// draining the battery?"). It reads through the Core sensor protocols only (`context.sensors`,
// the same snapshot the dashboard's export uses), so this target never imports QalmSensors.
//
// - Policy `.auto`: no prompt in chat. Inside an Automation the ToolBox raises every tool to
//   "confirm each time" (10B.3), this one included.
// - Never includes a metric whose descriptor is `isIdentifying` (serial numbers, SSID, addresses).
// - Exists only inside a conversation the user started: it is a chat tool, with no verb of its own.

struct ReadTelemetryTool: ClaudeTool {
    static let name = "read_telemetry"
    static let description = "Read this Mac's current sensor readings: battery and power, temperatures and fans, CPU, GPU and memory, storage, display, network, audio, peripherals and system state. Optionally limit them to some categories. Values are a fresh snapshot with units. Identifying values such as serial numbers, Wi-Fi names and addresses are never included."
    static let parameters = [
        ToolParameter(name: "categories", kind: .string,
                      description: "Comma-separated categories to read, from: \(TelemetrySnapshot.categoryNames.joined(separator: ", ")). Leave empty to read all of them.",
                      required: false),
    ]

    func policy(for input: [String: JSON]) -> ToolPolicy { .auto }

    @MainActor func run(input: [String: JSON], context: AppContext) async -> ToolOutput {
        let hub = context.sensors
        guard !hub.catalog.isEmpty else {
            return .error("Sensors are switched off in qalm, so there are no readings. The user can turn them on in Settings.")
        }
        let parsed = TelemetrySnapshot.parseCategories(input["categories"]?.stringValue)
        let categories: Set<MetricCategory>
        switch parsed {
        case .failure(let unknown):
            return .error("Unknown categor\(unknown.names.count == 1 ? "y" : "ies"): \(unknown.names.joined(separator: ", ")). Valid: \(TelemetrySnapshot.categoryNames.joined(separator: ", ")).")
        case .success(let set):
            categories = set
        }
        let readings = await hub.snapshot(categories)
        return .ok(TelemetrySnapshot.render(readings: readings, descriptor: { hub.descriptor($0) }, now: Date()))
    }
}

enum TelemetrySnapshot {
    /// A reply larger than this is cut at a whole metric and marked `"truncated": true`.
    static let maxBytes = 60_000

    static var categoryNames: [String] { MetricCategory.allCases.map(\.rawValue) }

    /// Accepts the raw names, case-insensitively and ignoring `_`, `-` and spaces
    /// (`audio_capture` is `audioCapture`). Empty or nil means every category.
    struct UnknownCategories: Error, Equatable { var names: [String] }

    static func parseCategories(_ text: String?) -> Result<Set<MetricCategory>, UnknownCategories> {
        let items = (text ?? "").split(whereSeparator: { $0 == "," || $0 == ";" }).map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !items.isEmpty else { return .success(Set(MetricCategory.allCases)) }
        func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        var found = Set<MetricCategory>()
        var unknown: [String] = []
        for item in items {
            if key(item) == "all" { return .success(Set(MetricCategory.allCases)) }
            if let category = MetricCategory.allCases.first(where: { key($0.rawValue) == key(item) }) {
                found.insert(category)
            } else {
                unknown.append(item)
            }
        }
        return unknown.isEmpty ? .success(found) : .failure(UnknownCategories(names: unknown))
    }

    /// The snapshot schema of the dashboard's export (schema qalm.snapshot/1, spec 7.5), without the
    /// "host" block: `{schema, takenAt, metrics: [{id, title, category, value, unit, state, quality,
    /// source: {class, detail}, sampledAt}]}`, in category then id order. Readings without a
    /// descriptor, metrics the taxonomy marks not available, and every reading whose descriptor is
    /// identifying are left out. The export's encoder lives in QalmTelemetry, which this target may
    /// not import, so this mirrors it (see the PR's Core change requests).
    static func render(readings: [MetricReading], descriptor: (MetricID) -> MetricDescriptor?, now: Date) -> String {
        let categoryOrder = Dictionary(uniqueKeysWithValues: MetricCategory.allCases.enumerated().map { ($1, $0) })
        var entries: [(order: Int, id: String, json: JSON)] = []
        for reading in readings {
            guard let d = descriptor(reading.id), !d.isIdentifying else { continue }
            if MetricTaxonomy.leaf(d.id)?.status == .notAvailable { continue }
            var state = MetricState.normal
            if case .number(let n) = reading.value { state = d.state(for: n) }
            let object: [String: JSON] = [
                "id": .string(d.id.rawValue),
                "title": .string(d.title),
                "category": .string(d.category.rawValue),
                "value": jsonValue(reading.value, fractionDigits: d.fractionDigits),
                "unit": .string(d.unit.symbol),
                "state": .string(state.rawValue),
                "quality": .string(quality(reading.quality)),
                "source": ["class": .string(sourceClass(d.source)), "detail": .string(sourceDetail(d.source))],
                "sampledAt": .string(iso(reading.date, fractional: true)),
            ]
            entries.append((categoryOrder[d.category] ?? 0, d.id.rawValue, .object(object)))
        }
        entries.sort { $0.order != $1.order ? $0.order < $1.order : $0.id < $1.id }

        var kept: [JSON] = []
        var size = 0
        var truncated = false
        for entry in entries {
            let bytes = entry.json.encoded().count
            if size + bytes > maxBytes { truncated = true; break }
            size += bytes
            kept.append(entry.json)
        }
        var root: [String: JSON] = ["schema": "qalm.snapshot/1", "takenAt": .string(iso(now, fractional: false)),
                                    "metrics": .array(kept)]
        if truncated { root["truncated"] = true }
        if kept.isEmpty { root["note"] = "No readings were available for those categories." }
        return JSON.object(root).encodedString
    }

    /// P public, U undocumented key, X private framework (spec 7.3).
    static func sourceClass(_ source: MetricSource) -> String {
        switch source {
        case .publicAPI, .commandLine, .derived: return "P"
        case .undocumentedKey: return "U"
        case .privateFramework: return "X"
        }
    }

    static func sourceDetail(_ source: MetricSource) -> String {
        switch source {
        case .publicAPI(let d), .undocumentedKey(let d), .privateFramework(let d), .commandLine(let d), .derived(let d): return d
        }
    }

    static func iso(_ date: Date, fractional: Bool) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.formatOptions = fractional ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func quality(_ quality: MetricReading.Quality) -> String {
        switch quality {
        case .measured: return "measured"
        case .estimated: return "estimated"
        case .stale: return "stale"
        }
    }

    private static func jsonValue(_ value: MetricValue, fractionDigits: Int) -> JSON {
        switch value {
        case .number(let n): return number(n, fractionDigits: fractionDigits)
        case .vector(let values): return .array(values.map { number($0, fractionDigits: fractionDigits) })
        case .text(let text): return .string(text)
        case .flag(let flag): return .bool(flag)
        }
    }

    private static func number(_ n: Double, fractionDigits: Int) -> JSON {
        guard n.isFinite else { return .null }
        let scale = pow(10, Double(max(0, fractionDigits)))
        return .double((n * scale).rounded() / scale)
    }
}
