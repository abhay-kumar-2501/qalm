import Foundation
import QalmCore

/// The text and numbers the inspector v2 shows (spec 7), derived from a descriptor, a reading and
/// what the hub reports. Pure, so every block's data mapping is tested without a window.
enum InspectorContent {
    // MARK: Reading

    /// "Measured", "Estimated", "Stale", or "No reading".
    static func qualityWord(_ reading: MetricReading?) -> String {
        guard let reading else { return "No reading" }
        switch reading.quality {
        case .measured: return "Measured"
        case .estimated: return "Estimated"
        case .stale: return "Stale"
        }
    }

    /// `Measured · 0.4 s ago · 1.0 Hz`.
    static func readingLine(_ reading: MetricReading?, age: TimeInterval?, rate: String) -> String {
        var parts = [qualityWord(reading)]
        if let age { parts.append("\(MetricPresentation.ageLabel(age)) ago") }
        parts.append(rate)
        return parts.joined(separator: " · ")
    }

    /// One row of a vector's element list: a label, the value text and a 0...1 bar length.
    struct Element: Equatable, Identifiable {
        let id: Int
        let label: String
        let text: String
        let fraction: Double
    }

    /// The elements of a vector. Per-core metrics take their labels from `cpu.coreMap`
    /// (`E 0–5 · P 6–9` gives `E0` … `P9`); cells are `Cell 1` …; anything else is numbered.
    /// Bars are against the descriptor's range, or against the largest element without one.
    static func elements(_ values: [Double], descriptor: MetricDescriptor, coreMap: String?) -> [Element] {
        let labels = coreMap.flatMap(coreLabels) ?? [:]
        let perCore = descriptor.id.rawValue.lowercased().contains("percore")
        let isCell = descriptor.id.rawValue.lowercased().contains("cell")
        let peak = values.filter(\.isFinite).map(abs).max() ?? 0
        return values.enumerated().map { index, value in
            let label = perCore ? (labels[index] ?? "Core \(index)") : isCell ? "Cell \(index + 1)" : "\(index + 1)"
            let fraction = MetricPresentation.fraction(value, range: descriptor.range)
                ?? (peak > 0 && value.isFinite ? min(abs(value) / peak, 1) : 0)
            let text = TelemetryFormat.value(value, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits)
            return Element(id: index, label: label, text: text, fraction: fraction)
        }
    }

    /// Core index to label from `cpu.coreMap` text (`E 0–5 · P 6–9`, hyphen or en dash, `·` or
    /// `,` between clusters). Nil when nothing parses, so the caller falls back to numbers.
    static func coreLabels(_ text: String) -> [Int: String]? {
        var labels: [Int: String] = [:]
        let clusters = text.split(whereSeparator: { $0 == "·" || $0 == "," || $0 == ";" })
        for cluster in clusters {
            let words = cluster.split(separator: " ", omittingEmptySubsequences: true)
            guard words.count >= 2, let name = words.first.map(String.init), name.first?.isLetter == true else { continue }
            let bounds = words[1].split(whereSeparator: { $0 == "–" || $0 == "-" || $0 == "—" }).compactMap { Int($0) }
            guard let lo = bounds.first else { continue }
            let hi = bounds.count > 1 ? bounds[1] : lo
            guard hi >= lo, hi - lo < 256 else { continue }
            for index in lo...hi { labels[index] = "\(name)\(index)" }
        }
        return labels.isEmpty ? nil : labels
    }

    // MARK: Provenance

    /// The class tag: `P`, `U`, `X`, `CLI` or `Derived`.
    static func classTag(_ source: MetricSource) -> String {
        switch source {
        case .commandLine: "CLI"
        case .derived: "Derived"
        default: SourceClass(source).rawValue
        }
    }

    /// The source words in sentence case: "Public API", "Undocumented key", …
    static func sourceWords(_ source: MetricSource) -> String {
        switch source {
        case .publicAPI: "Public API"
        case .undocumentedKey: "Undocumented key"
        case .privateFramework: "Private framework"
        case .commandLine: "Command-line tool"
        case .derived: "Derived"
        }
    }

    /// "Verified" / "Unverified", nil for a metric outside the taxonomy (or not available).
    static func taxonomyStatus(_ id: MetricID) -> String? {
        switch MetricTaxonomy.leaf(id)?.status {
        case .verified?: "Verified"
        case .unverified?: "Unverified"
        case .notAvailable?, nil: nil
        }
    }

    /// The buffer as a bar: filled segments out of `segments`, and the `600 of 720` caption.
    /// A buffer with anything in it fills at least one segment; a full one fills them all.
    struct BufferFill: Equatable {
        let filled: Int
        let segments: Int
        let caption: String
    }

    static func bufferFill(count: Int, capacity: Int, segments: Int = 10) -> BufferFill {
        let count = max(count, 0)
        guard capacity > 0, segments > 0 else { return BufferFill(filled: 0, segments: segments, caption: "\(count) samples") }
        let ratio = min(Double(count) / Double(capacity), 1)
        var filled = Int((ratio * Double(segments)).rounded())
        if count > 0 { filled = max(filled, 1) }
        if count < capacity { filled = min(filled, segments - 1) }
        return BufferFill(filled: filled, segments: segments, caption: "\(count) of \(capacity)")
    }

    /// "Cap 4.0 Hz": the fastest rate the probe allows, at the current power situation.
    static func capLine(_ descriptor: MetricDescriptor, onBattery: Bool, lowPower: Bool) -> String {
        "Cap \(MetricPresentation.rateLabel(demand: .fast, cap: descriptor.maxDemand, onBattery: onBattery, lowPower: lowPower))"
    }

    // MARK: Limits and relations

    /// "Caution ≥ 40 °C · Warning ≥ 45 °C"; nil without thresholds.
    static func limitsText(_ d: MetricDescriptor) -> String? {
        func f(_ v: Double) -> String { TelemetryFormat.value(v, unit: d.unit, fractionDigits: d.fractionDigits) }
        var parts: [String] = []
        if let v = d.warnAbove { parts.append("Caution ≥ \(f(v))") }
        if let v = d.criticalAbove { parts.append("Warning ≥ \(f(v))") }
        if let v = d.warnBelow { parts.append("Caution ≤ \(f(v))") }
        if let v = d.criticalBelow { parts.append("Warning ≤ \(f(v))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The other metrics of the same taxonomy sub-branch that are in the catalogue, in taxonomy
    /// order, never a not-available leaf; at most `limit`.
    static func related(to id: MetricID, catalog: [MetricDescriptor], limit: Int = 8) -> [MetricDescriptor] {
        guard let leaf = MetricTaxonomy.leaf(id) else { return [] }
        let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return MetricTaxonomy.leaves
            .filter { $0.category == leaf.category && $0.subBranch == leaf.subBranch && $0.id != id && $0.status != .notAvailable }
            .compactMap { byID[$0.id] }
            .prefix(limit)
            .map { $0 }
    }

    // MARK: Statistics

    /// The six cells of the statistics grid: Now, Min, Avg, Max, σ, Δ per minute.
    static func statistics(_ stats: SeriesStats, now: Double?, descriptor d: MetricDescriptor) -> [(label: String, value: String)] {
        let signed = MetricPresentation.isSigned(d)
        func f(_ v: Double, signed: Bool = signed) -> String {
            TelemetryFormat.value(v, unit: d.unit, fractionDigits: d.fractionDigits, signed: signed)
        }
        let delta = stats.slope.map { "\(HUDFormat.value($0, unit: d.unit, fractionDigits: d.fractionDigits, signed: true))/min" } ?? "--"
        return [
            ("Now", now.map { f($0) } ?? "--"),
            ("Min", f(stats.min)),
            ("Avg", f(stats.average)),
            ("Max", f(stats.max)),
            ("σ", f(stats.standardDeviation, signed: false)),
            ("Δ per min", delta),
        ]
    }

    // MARK: No selection

    /// "Sensor activity" rows from the hub's load: probes, timers, samples per second, tiers.
    static func activity(_ load: SensorLoad) -> [(label: String, value: String)] {
        let tiers = load.timedTiers.sorted().map { tier -> String in
            switch tier {
            case .passive: "Passive"
            case .event: "Event"
            case .slow: "Slow"
            case .ambient: "Ambient"
            case .live: "Live"
            case .fast: "Fast"
            }
        }
        return [
            ("Probes running", "\(load.runningProbes)"),
            ("Timers", "\(load.timers)"),
            ("Samples per second", String(format: "%.1f", load.samplesPerSecond)),
            ("Tiers running", tiers.isEmpty ? "None" : tiers.joined(separator: ", ")),
        ]
    }
}
