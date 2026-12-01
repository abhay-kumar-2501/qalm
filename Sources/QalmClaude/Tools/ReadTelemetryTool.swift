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

    /// The dashboard export's JSON (schema qalm.snapshot/1, spec 7.5), built and encoded by Core's
    /// `SnapshotEncoder`, the same code the export uses, so the two match byte for byte for the
    /// same readings. Two differences, both by design: identifying metrics are always left out
    /// (the export's "Include identifiers" is never on here) and there is no history block. The
    /// `host` block is kept: model, chip and macOS version identify the kind of Mac, not the Mac,
    /// and they help answer "is this normal for this machine?". When the text would exceed
    /// `maxBytes`, metrics are dropped from the end (whole metrics) and `"truncated": true` is set;
    /// an empty result carries a `note`. Both keys are absent from the export.
    static func render(readings: [MetricReading], descriptor: (MetricID) -> MetricDescriptor?, now: Date) -> String {
        var document = SnapshotEncoder.document(readings: readings, descriptor: descriptor, includeIdentifiers: false,
                                                takenAt: now)
        if document.metrics.isEmpty { document.note = "No readings were available for those categories." }
        var text = (try? SnapshotEncoder.json(document)) ?? "{}"
        if text.utf8.count > maxBytes {
            // The longest prefix of whole metrics that fits, found by bisection on the encoded text.
            let all = document.metrics
            document.truncated = true
            var low = 0, high = all.count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                document.metrics = Array(all.prefix(mid))
                if ((try? SnapshotEncoder.json(document)) ?? "").utf8.count <= maxBytes { low = mid } else { high = mid - 1 }
            }
            document.metrics = Array(all.prefix(low))
            text = (try? SnapshotEncoder.json(document)) ?? "{}"
        }
        return text
    }
}
