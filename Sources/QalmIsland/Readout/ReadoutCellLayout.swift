import AppKit
import QalmCore

/// One drawn cell of the menu bar readout, with its fixed width. Equatable, and quantised where
/// it carries a picture (ring and bar in pixel steps, trend points and core bars in whole
/// points), so an unchanged picture compares equal and is not redrawn.
struct ReadoutCellSpec: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case value
        /// Arc length in 1/32 of the ring; nil without a value.
        case ring(step: Int?)
        /// Level in 1/28 of the capsule (one step per pixel at 2x); nil without a value.
        case bar(step: Int?)
        /// One y per point column (0...`trendLevels`), -1 for a gap.
        case trend(points: [Int])
        /// One level per element (0...`coreLevels`), drawn in order; a cluster gap before
        /// `clusterBreak` when the core map is known.
        case cores(levels: [Int], clusterBreak: Int?)
        /// The second line (the partner); the first line is `text`.
        case pair(second: String)
    }

    var metric: MetricID
    var kind: Kind
    var mark: ReadoutMark
    /// Value text (the first line of a pair). Empty for cores.
    var text: String
    /// The fixed slot the text is drawn right-aligned in.
    var textWidth: CGFloat
    var state: MetricState
    /// The cell's whole width, fixed for the descriptor and style.
    var width: CGFloat

    /// Whether the cell draws the alert mark and the state colour.
    var isAlerting: Bool { state != .normal }
}

/// What the layout needs for one field.
struct ReadoutCellInput: Sendable {
    var piece: ReadoutPiece
    var style: ReadoutCellStyle
    /// Samples of the shown metric, any age (the layout keeps the last `trendWindow`).
    var samples: [MetricSample] = []
    /// The latest vector, for `cores`.
    var vector: [Double]?
    /// Logical CPU order, P cluster first, and the number of P cores (from `cpu.coreMap`).
    var coreOrder: ReadoutCoreOrder?
    /// The partner field, for `pair`.
    var partner: ReadoutPiece?
}

/// Logical CPU numbers in drawing order (P first) and where the E cluster starts.
struct ReadoutCoreOrder: Equatable, Sendable {
    var order: [Int]
    var clusterBreak: Int?

    /// Parses `cpu.coreMap` text ("E 0–5 · P 6–9"); nil when it cannot.
    static func parse(_ text: String) -> ReadoutCoreOrder? {
        var p: [Int] = []
        var e: [Int] = []
        for part in text.components(separatedBy: "·") {
            let words = part.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard words.count == 2 else { continue }
            let bounds = words[1].split(whereSeparator: { $0 == "–" || $0 == "-" })
                .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard let low = bounds.first, let high = bounds.last, high >= low, high - low < 256 else { continue }
            switch words[0].uppercased() {
            case "P": p += Array(low...high)
            case "E": e += Array(low...high)
            default: continue
            }
        }
        guard !p.isEmpty || !e.isEmpty else { return nil }
        return ReadoutCoreOrder(order: p + e, clusterBreak: (!p.isEmpty && !e.isEmpty) ? p.count : nil)
    }
}

/// Fields, styles and the ladder level → cells with fixed widths (telemetry spec 8.2, 8.3).
/// Pure apart from text measurement, which depends only on the system font.
enum ReadoutCellLayout {
    // Geometry of spec 8.1 (points).
    static let barHeight: CGFloat = 22
    static let contentHeight: CGFloat = 16
    static let cellGap: CGFloat = 8
    static let outerPadding: CGFloat = 2
    static let markWidth: CGFloat = 12
    static let markGap: CGFloat = 3
    static let ringSize: CGFloat = 14
    static let ringSteps = 32
    static let barSize = CGSize(width: 4, height: 14)
    static let barSteps = 28
    static let trendSize = CGSize(width: 28, height: 12)
    static let trendLevels = 11
    static let trendWindow: TimeInterval = 120
    static let coreBar = CGSize(width: 2, height: 12)
    static let coreLevels = 12
    static let pairLineHeight: CGFloat = 9
    /// Empty trend columns bridged by the line: about three ambient (5 s) sample periods.
    static let trendBridge = 4

    static var valueFont: NSFont { NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium) }
    static var pairFont: NSFont { NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .medium) }
    static var labelFont: NSFont { NSFont.systemFont(ofSize: 10, weight: .medium) }

    /// The cells for a ladder level. `glyph` and `island` draw no cells (the ring and the Island
    /// take over), so they give none.
    static func cells(_ inputs: [ReadoutCellInput], level: ReadoutLadder.Level, now: Date) -> [ReadoutCellSpec] {
        switch level {
        case .glyph, .island:
            return []
        case .full:
            return inputs.map { cell($0, style: $0.style, now: now) }
        case .compact, .dropped:
            // The formatter already dropped fields, marks and thin spaces; every cell is a value
            // (cores show their mean, a pair its primary).
            return inputs.map { cell($0, style: .value, now: now) }
        }
    }

    /// The whole image width for a row of cells.
    static func width(of cells: [ReadoutCellSpec]) -> CGFloat {
        guard !cells.isEmpty else { return 0 }
        return outerPadding * 2 + cells.reduce(0) { $0 + $1.width } + cellGap * CGFloat(cells.count - 1)
    }

    // MARK: One cell

    static func cell(_ input: ReadoutCellInput, style requested: ReadoutCellStyle, now: Date) -> ReadoutCellSpec {
        let piece = input.piece
        let descriptor = piece.descriptor
        let style = effectiveStyle(requested, input: input)
        let slot = textSlot(descriptor: descriptor, width: piece.width, compact: piece.compact, font: valueFont)
        let alert: CGFloat = piece.state == .normal ? 0 : markWidth + markGap
        var spec = ReadoutCellSpec(metric: piece.field.metric, kind: .value, mark: .none, text: piece.body,
                                   textWidth: slot, state: piece.state, width: 0)
        switch style {
        case .value:
            spec.mark = piece.mark
            spec.width = alert + markSlot(piece.mark) + slot
        case .ring:
            let step = ReadoutRing.fraction(value: piece.value, range: descriptor.range).map { Int(($0 * Double(ringSteps)).rounded()) }
            spec.kind = .ring(step: step)
            spec.width = alert + ringSize + markGap + slot
        case .bar:
            let step = ReadoutRing.fraction(value: piece.value, range: descriptor.range).map { Int(($0 * Double(barSteps)).rounded()) }
            spec.kind = .bar(step: step)
            spec.width = alert + barSize.width + markGap + slot
        case .trend:
            spec.kind = .trend(points: trendPoints(input.samples, now: now))
            spec.width = alert + trendSize.width + markGap + slot
        case .cores:
            let (levels, clusterBreak) = coreLevels(input.vector ?? [], order: input.coreOrder, range: descriptor.range)
            spec.kind = .cores(levels: levels, clusterBreak: clusterBreak)
            spec.text = ""
            spec.textWidth = 0
            spec.width = alert + CGFloat(levels.count) * (coreBar.width + 1) + 2
        case .pair:
            let partner = input.partner!   // effectiveStyle guarantees it
            let first = pairLine(piece)
            let second = pairLine(partner)
            spec.text = first
            spec.kind = .pair(second: second)
            spec.state = max(piece.state, partner.state)
            let widest = max(pairSlot(piece), pairSlot(partner))
            spec.textWidth = widest
            spec.width = (spec.state == .normal ? 0 : markWidth + markGap) + widest
        }
        return spec
    }

    /// The requested style when it can draw this input, otherwise `value`.
    static func effectiveStyle(_ style: ReadoutCellStyle, input: ReadoutCellInput) -> ReadoutCellStyle {
        let descriptor = input.piece.descriptor
        switch style {
        case .value: return .value
        case .ring, .bar: return descriptor.range != nil ? style : .value
        case .trend: return descriptor.keepsHistory ? .trend : .value
        case .cores:
            let count = input.vector?.count ?? 0
            return count > 0 ? .cores : .value
        case .pair: return input.partner != nil ? .pair : .value
        }
    }

    // MARK: Widths

    static func measure(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    static func markSlot(_ mark: ReadoutMark) -> CGFloat {
        switch mark {
        case .none: 0
        case .symbol: markWidth + markGap
        case .label(let text): measure(text, font: labelFont) + markGap
        }
    }

    /// The widest text a descriptor's padded number and unit can take: every number character
    /// as a digit (figure spaces, points and signs are no wider), and the widest SI prefix.
    static func textSlot(descriptor: MetricDescriptor, width: Int, compact: Bool, font: NSFont) -> CGFloat {
        let digits = String(repeating: "0", count: max(width, ReadoutFormatter.placeholder.count))
        let space = compact ? "" : HUDFormat.thinSpace
        let symbol = descriptor.unit.symbol
        let variants: [String]
        switch descriptor.unit {
        case .bytes, .bytesPerSecond, .bitsPerSecond, .hertz:
            variants = ["", "k", "M", "G", "T"].map { $0 + symbol }
        default:
            variants = [symbol]
        }
        return variants.map { measure($0.isEmpty ? digits : digits + space + $0, font: font) }.max() ?? 0
    }

    static func pairLine(_ piece: ReadoutPiece) -> String {
        let lead = ReadoutPairs.lead(for: piece.descriptor.id)
        return lead.isEmpty ? piece.body : lead + " " + piece.body
    }

    static func pairSlot(_ piece: ReadoutPiece) -> CGFloat {
        let lead = ReadoutPairs.lead(for: piece.descriptor.id)
        let leadWidth = lead.isEmpty ? 0 : measure(lead + " ", font: pairFont)
        return leadWidth + textSlot(descriptor: piece.descriptor, width: piece.width, compact: piece.compact, font: pairFont)
    }

    // MARK: Pictures

    /// The last `trendWindow` seconds in `trendSize.width` columns: each column the last sample
    /// in it, scaled to the samples' span (flat lines sit mid-height); -1 for empty columns.
    static func trendPoints(_ samples: [MetricSample], now: Date) -> [Int] {
        let columns = Int(trendSize.width)
        let start = now.addingTimeInterval(-trendWindow)
        var values = [Double?](repeating: nil, count: columns)
        for sample in samples where sample.date >= start && sample.date <= now && sample.value.isFinite {
            let index = min(columns - 1, Int(sample.date.timeIntervalSince(start) / trendWindow * Double(columns)))
            values[index] = sample.value
        }
        let present = values.compactMap { $0 }
        guard let low = present.min(), let high = present.max() else { return [Int](repeating: -1, count: columns) }
        return values.map { value in
            guard let value else { return -1 }
            guard high - low > 1e-9 else { return trendLevels / 2 }
            return Int(((value - low) / (high - low) * Double(trendLevels)).rounded())
        }
    }

    /// Element levels (0...`coreLevels`) in core-map order when the map matches the vector.
    static func coreLevels(_ vector: [Double], order: ReadoutCoreOrder?, range: ClosedRange<Double>?) -> ([Int], Int?) {
        let scale = range ?? 0...100
        func level(_ value: Double) -> Int {
            let fraction = ReadoutRing.fraction(value: value, range: scale) ?? 0
            return Int((fraction * Double(coreLevels)).rounded())
        }
        if let order, order.order.count == vector.count, order.order.allSatisfy({ vector.indices.contains($0) }) {
            return (order.order.map { level(vector[$0]) }, order.clusterBreak)
        }
        return (vector.map(level), nil)
    }
}

/// Gathers the layout's inputs from the hub (main actor; reads only, places no demand).
@MainActor enum ReadoutCellSource {
    static let coreMap: MetricID = "cpu.coreMap"

    /// The metrics the cells read: each field, its charging substitute and, for `pair`, its partner.
    static func ids(for fields: [ReadoutPin], styles: [String: String]) -> Set<MetricID> {
        var ids = Set<MetricID>()
        for field in fields {
            ids.insert(field.metric)
            if let substitute = field.chargingSubstitute { ids.insert(substitute) }
            if ReadoutCellStyle.stored(field.metric, in: styles) == .pair, let partner = ReadoutPairs.partner(of: field.metric) {
                ids.insert(partner)
            }
        }
        return ids
    }

    /// Whether any field asks for `cores` (the core map is then followed at `.event`).
    static func needsCoreMap(_ fields: [ReadoutPin], styles: [String: String]) -> Bool {
        fields.contains { ReadoutCellStyle.stored($0.metric, in: styles) == .cores }
    }

    static func pieces(hub: any SensorHubProviding, fields: [ReadoutPin], compact: Bool, colorByState: Bool,
                       level: ReadoutLadder.Level, styles: [String: String] = [:]) -> [ReadoutPiece] {
        var descriptors: [MetricID: MetricDescriptor] = [:]
        var values: [MetricID: MetricValue] = [:]
        for id in ids(for: fields, styles: styles) {
            descriptors[id] = hub.descriptor(id)
            values[id] = hub.latest(id)?.value
        }
        let charging = hub.latest(ReadoutDefaults.isCharging)?.value.flag ?? false
        return ReadoutFormatter.pieces(fields: fields, descriptors: descriptors, values: values, isCharging: charging,
                                       compact: compact, colorByState: colorByState, level: level)
    }

    /// The cells for the current hub state.
    static func cells(hub: any SensorHubProviding, fields: [ReadoutPin], styles: [String: String], compact: Bool,
                      colorByState: Bool, level: ReadoutLadder.Level, now: Date) -> [ReadoutCellSpec] {
        let shown = pieces(hub: hub, fields: fields, compact: compact, colorByState: colorByState, level: level, styles: styles)
        let order = (hub.latest(coreMap)?.value).flatMap { value -> ReadoutCoreOrder? in
            if case .text(let text) = value { return ReadoutCoreOrder.parse(text) }
            return nil
        }
        let inputs = shown.map { piece -> ReadoutCellInput in
            let style = ReadoutCellStyle.stored(piece.field.metric, in: styles)
            var input = ReadoutCellInput(piece: piece, style: style)
            let id = piece.descriptor.id
            switch style {
            case .trend:
                input.samples = hub.history(id)
            case .cores:
                if case .vector(let vector) = hub.latest(id)?.value { input.vector = vector }
                input.coreOrder = order
            case .pair:
                if let partnerID = ReadoutPairs.partner(of: id), let partnerDescriptor = hub.descriptor(partnerID) {
                    let partnerField = ReadoutPin(metric: partnerID, format: .bare)
                    input.partner = ReadoutFormatter.pieces(
                        fields: [partnerField], descriptors: [partnerID: partnerDescriptor],
                        values: hub.latest(partnerID).map { [partnerID: $0.value] } ?? [:],
                        isCharging: false, compact: piece.compact, colorByState: colorByState, level: .full).first
                }
            case .value, .ring, .bar:
                break
            }
            return input
        }
        return ReadoutCellLayout.cells(inputs, level: level, now: now)
    }
}
