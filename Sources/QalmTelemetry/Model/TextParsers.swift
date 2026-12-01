import Foundation

// Tolerant parsers for the text metrics the instruments read structure from (spec 0.3). Pure:
// a parse failure returns nil and the view falls back to its plain card.

/// `cpu.coreMap`: `E 0–5 · P 6–9` (also `E 0,2,4 · P 1,3,5`, hyphens or en dashes).
public struct CoreMapText: Sendable, Equatable {
    public enum Kind: String, Sendable { case performance = "P", efficiency = "E" }

    public struct Cluster: Sendable, Equatable {
        public var kind: Kind
        /// Logical CPU numbers, ascending.
        public var cpus: [Int]
    }

    /// Clusters in display order: performance first, then efficiency.
    public var clusters: [Cluster]

    public var performance: [Int] { clusters.first { $0.kind == .performance }?.cpus ?? [] }
    public var efficiency: [Int] { clusters.first { $0.kind == .efficiency }?.cpus ?? [] }

    /// Logical CPU numbers in display order (P first).
    public var order: [Int] { clusters.flatMap(\.cpus) }

    /// Row labels in display order: `P1 … Pn`, then `E1 … En`.
    public var labels: [String] {
        clusters.flatMap { c in c.cpus.indices.map { "\(c.kind.rawValue)\($0 + 1)" } }
    }

    /// Index in `order` where the efficiency cluster starts (for the cluster gap), nil with one cluster.
    public var clusterBreak: Int? {
        clusters.count > 1 ? clusters[0].cpus.count : nil
    }

    public static func parse(_ text: String?) -> CoreMapText? {
        guard let text, !text.isEmpty else { return nil }
        var found: [Cluster] = []
        for part in text.components(separatedBy: "·") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let first = trimmed.first, let kind = Kind(rawValue: String(first).uppercased()) else { continue }
            let rest = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            guard let cpus = numbers(rest), !cpus.isEmpty else { continue }
            if !found.contains(where: { $0.kind == kind }) { found.append(Cluster(kind: kind, cpus: cpus)) }
        }
        guard !found.isEmpty else { return nil }
        found.sort { a, _ in a.kind == .performance }
        return CoreMapText(clusters: found)
    }

    /// `0–5` or `0-5` or `0,2,4` or `7`.
    static func numbers(_ text: String) -> [Int]? {
        var result: [Int] = []
        for item in text.components(separatedBy: ",") {
            let token = item.trimmingCharacters(in: .whitespaces)
            let bounds = token.components(separatedBy: CharacterSet(charactersIn: "–-—")).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            if bounds.count == 2, let lo = Int(bounds[0]), let hi = Int(bounds[1]), lo <= hi, hi - lo < 512 {
                result.append(contentsOf: lo...hi)
            } else if bounds.count == 1, let v = Int(bounds[0]) {
                result.append(v)
            } else {
                return nil
            }
        }
        return Array(Set(result)).sorted()
    }

    /// Reorders a logical-order vector (`cpu.load.perCore`) into display order. Indices beyond
    /// the vector are skipped.
    public func reorder(_ values: [Double]) -> [Double] {
        order.compactMap { values.indices.contains($0) ? values[$0] : nil }
    }
}

/// `cpu.dvfsTables`: `E 900–2892 MHz (8): 900 1080 … · P 912–4464 MHz (20): … · GPU …`.
public struct DVFSTableText: Sendable, Equatable {
    /// Frequency states in MHz, ascending and de-duplicated, keyed `E`, `P`, `GPU`.
    public var tables: [String: [Double]]

    public var efficiency: [Double]? { tables["E"] }
    public var performance: [Double]? { tables["P"] }
    public var gpu: [Double]? { tables["GPU"] }

    public static func parse(_ text: String?) -> DVFSTableText? {
        guard let text, !text.isEmpty else { return nil }
        var tables: [String: [Double]] = [:]
        for part in text.components(separatedBy: "·") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let space = trimmed.firstIndex(of: " ") else { continue }
            let label = String(trimmed[..<space]).uppercased()
            guard ["E", "P", "GPU"].contains(label) else { continue }
            let list: Substring
            if let colon = trimmed.firstIndex(of: ":") {
                list = trimmed[trimmed.index(after: colon)...]
            } else {
                continue
            }
            let values = list.split(whereSeparator: { $0 == " " || $0 == "," })
                .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                .filter { $0.isFinite && $0 > 0 }
            let unique = Array(Set(values)).sorted()
            if !unique.isEmpty { tables[label] = unique }
        }
        return tables.isEmpty ? nil : DVFSTableText(tables: tables)
    }
}

/// Text-log metrics as rows (spec 4.14): `system.sleepLog`, `bluetooth.connectEvents`,
/// `audio.clients`, `cpu.top`. A line that does not match the expected shape is kept verbatim.
public enum EventLines {
    public struct Row: Sendable, Equatable, Identifiable {
        public var id: Int
        /// Leading time (`14:02`, `2026-12-01 14:02:10`), when the line starts with one.
        public var time: String?
        public var text: String
        /// A trailing percentage (`cpu.top`: `WindowServer 12.3%`).
        public var percent: Double?
    }

    /// Splits on newlines, or on " · " when the text is one line.
    public static func rows(_ text: String?) -> [Row] {
        guard let text else { return [] }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let lines = trimmed.contains("\n")
            ? trimmed.components(separatedBy: .newlines)
            : trimmed.components(separatedBy: " · ")
        return lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.enumerated().map { i, line in
            row(i, line)
        }
    }

    static func row(_ index: Int, _ line: String) -> Row {
        var rest = Substring(line)
        var time: String?
        // A leading time: digits and separators up to the first letter-bearing token.
        let tokens = line.split(separator: " ", maxSplits: 2)
        if let first = tokens.first, looksLikeTime(first) {
            if tokens.count > 1, looksLikeTime(tokens[1]), first.contains("-") {
                time = "\(first) \(tokens[1])"
                rest = tokens.count > 2 ? tokens[2] : ""
            } else {
                time = String(first)
                rest = line.dropFirst(first.count)
            }
        }
        var text = rest.trimmingCharacters(in: .whitespaces)
        var percent: Double?
        if text.hasSuffix("%"), let space = text.lastIndex(of: " "),
           let v = Double(text[text.index(after: space)...].dropLast()) {
            percent = v
            text = String(text[..<space]).trimmingCharacters(in: .whitespaces)
        }
        if text.isEmpty { text = line }
        return Row(id: index, time: time, text: text, percent: percent)
    }

    static func looksLikeTime(_ token: Substring) -> Bool {
        guard token.count >= 4, token.contains(":") || token.contains("-") else { return false }
        return token.allSatisfy { $0.isNumber || $0 == ":" || $0 == "-" || $0 == "." || $0 == "T" }
            && token.first?.isNumber == true
    }
}
