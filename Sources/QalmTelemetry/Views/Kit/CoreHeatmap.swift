import QalmCore
import SwiftUI

/// Pure layout for `CoreHeatmap` and the sensor trail strip (spec 4.5).
enum HeatmapGeometry {
    static let rowHeight: CGFloat = 12
    static let rowGap: CGFloat = 1
    static let clusterGap: CGFloat = 7
    static let labelWidth: CGFloat = 24
    static let valueWidth: CGFloat = 36
    static let axisHeight: CGFloat = 12

    /// y of each row's top, with the cluster gap before `clusterBreak`.
    static func rowTops(count: Int, rowHeight: CGFloat = rowHeight, gap: CGFloat = rowGap,
                        clusterBreak: Int? = nil, clusterGap: CGFloat = clusterGap) -> [CGFloat] {
        var y: CGFloat = 0
        return (0..<count).map { i in
            if i > 0 { y += clusterBreak == i ? clusterGap : gap }
            defer { y += rowHeight }
            return y
        }
    }

    /// Height of the rows (no axis).
    static func height(count: Int, rowHeight: CGFloat = rowHeight, gap: CGFloat = rowGap, clusterBreak: Int? = nil,
                       clusterGap: CGFloat = clusterGap) -> CGFloat {
        guard count > 0 else { return 0 }
        let tops = rowTops(count: count, rowHeight: rowHeight, gap: gap, clusterBreak: clusterBreak, clusterGap: clusterGap)
        return (tops.last ?? 0) + rowHeight
    }

    /// The row under a y, or nil in a gap or outside.
    static func row(at y: CGFloat, tops: [CGFloat], rowHeight: CGFloat = rowHeight) -> Int? {
        tops.firstIndex { y >= $0 && y < $0 + rowHeight }
    }

    /// The column (0…columns-1) under an x across `width`.
    static func column(at x: CGFloat, width: CGFloat, columns: Int = VectorTrail.columns) -> Int? {
        guard width > 0, x >= 0, x < width else { return nil }
        return min(Int(x / width * CGFloat(columns)), columns - 1)
    }
}

/// Rows of a per-core heatmap in display order.
struct HeatmapRows: Equatable {
    /// Trail row (logical element) for each displayed row.
    var order: [Int]
    var labels: [String]
    var clusterBreak: Int?

    /// From the core map, or "Core 1…n" in logical order without one.
    static func make(map: CoreMapText?, count: Int) -> HeatmapRows {
        if let map, map.order.allSatisfy({ $0 < count }), map.order.count == count {
            return HeatmapRows(order: map.order, labels: map.labels, clusterBreak: map.clusterBreak)
        }
        return HeatmapRows(order: Array(0..<count), labels: (0..<count).map { "\($0 + 1)" }, clusterBreak: nil)
    }
}

/// Per-core load over the last ten minutes, one row per core (spec 4.5): performance cores
/// first, a cluster gap, then efficiency cores; 300 columns of 2 s drawn from the trail's
/// bitmap with no interpolation. Hover shows a crosshair and a tooltip; click selects the metric.
struct CoreHeatmap: View {
    var trail: VectorTrail
    var rows: HeatmapRows
    var selected: Bool = false
    var onSelect: () -> Void = {}
    /// Accessibility label ("Per-core load").
    var label: String = "Per-core load"
    var unit: MetricUnit = .percent
    var rowHeight: CGFloat = HeatmapGeometry.rowHeight
    var showsAxis = true
    var showsValues = true
    var cursor: Date? = nil

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hover: CGPoint?

    var body: some View {
        let revision = trail.revision
        let tops = HeatmapGeometry.rowTops(count: rows.order.count, rowHeight: rowHeight,
                                           gap: rowHeight >= 6 ? HeatmapGeometry.rowGap : 0,
                                           clusterBreak: rows.clusterBreak)
        let gridHeight = HeatmapGeometry.height(count: rows.order.count, rowHeight: rowHeight,
                                                gap: rowHeight >= 6 ? HeatmapGeometry.rowGap : 0, clusterBreak: rows.clusterBreak)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 4) {
                if showsValues {
                    labelsColumn(tops: tops, height: gridHeight)
                }
                grid(tops: tops, revision: revision)
                    .frame(height: gridHeight)
                if showsValues {
                    valuesColumn(tops: tops, height: gridHeight)
                }
            }
            if showsAxis {
                HStack(spacing: 0) {
                    Text("−10 min")
                    Spacer()
                    Text("−5 min")
                    Spacer()
                    Text("now")
                }
                .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
                .padding(.leading, showsValues ? HeatmapGeometry.labelWidth + 4 : 0)
                .padding(.trailing, showsValues ? HeatmapGeometry.valueWidth + 4 : 0)
                .frame(height: HeatmapGeometry.axisHeight)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spokenValue)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
    }

    private func labelsColumn(tops: [CGFloat], height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(rows.labels.enumerated()), id: \.offset) { i, text in
                Text(text).font(.caption2).foregroundStyle(.secondary)
                    .frame(width: HeatmapGeometry.labelWidth, height: rowHeight, alignment: .leading)
                    .offset(y: tops[i])
            }
        }
        .frame(width: HeatmapGeometry.labelWidth, height: height, alignment: .topLeading)
    }

    private func valuesColumn(tops: [CGFloat], height: CGFloat) -> some View {
        let latest = trail.latest
        return ZStack(alignment: .topTrailing) {
            ForEach(Array(rows.order.enumerated()), id: \.offset) { i, element in
                Text(latest.indices.contains(element) ? HUDFormat.value(latest[element], unit: unit, fractionDigits: 0) : "--")
                    .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: HeatmapGeometry.valueWidth, height: rowHeight, alignment: .trailing)
                    .offset(y: tops[i])
            }
        }
        .frame(width: HeatmapGeometry.valueWidth, height: height, alignment: .topTrailing)
    }

    private func grid(tops: [CGFloat], revision: Int) -> some View {
        let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        let image = trail.image(rgb: (Double(accent.redComponent), Double(accent.greenComponent), Double(accent.blueComponent)),
                                increasedContrast: contrast == .increased)
        let rows = self.rows
        let rowHeight = self.rowHeight
        return Canvas { context, size in
            _ = revision
            // Empty buckets: the track at reduced opacity under every row.
            for top in tops {
                context.fill(Path(CGRect(x: 0, y: top, width: size.width, height: rowHeight)),
                             with: .color(InstrumentInk.track.opacity(0.5)))
            }
            if let image {
                for (i, element) in rows.order.enumerated() where i < tops.count {
                    guard let line = image.cropping(to: CGRect(x: 0, y: element, width: image.width, height: 1)) else { continue }
                    // One pixel row per core: vertical flipping cannot show, and nearest-neighbour
                    // scaling keeps each 2 s bucket a hard-edged cell.
                    let rect = CGRect(x: 0, y: tops[i], width: size.width, height: rowHeight)
                    context.withCGContext { cg in
                        cg.interpolationQuality = .none
                        cg.draw(line, in: rect)
                    }
                }
            }
            if let hover, HeatmapGeometry.row(at: hover.y, tops: tops, rowHeight: rowHeight) != nil {
                var cross = Path()
                cross.move(to: CGPoint(x: hover.x, y: 0)); cross.addLine(to: CGPoint(x: hover.x, y: size.height))
                context.stroke(cross, with: .color(.primary.opacity(0.6)), lineWidth: 1)
            }
            if selected {
                context.stroke(Path(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: -1, dy: -1), cornerRadius: 3),
                               with: .color(.accentColor), lineWidth: 2)
            }
        }
        .onContinuousHover { phase in
            switch phase {
            case .active(let p): hover = p
            case .ended: hover = nil
            }
        }
        .overlay(alignment: .topLeading) {
            GeometryReader { proxy in
                if let hover, let text = tooltip(at: hover, tops: tops, width: proxy.size.width) {
                    Text(text)
                        .font(.caption).monospacedDigit()
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .nativeGlass(cornerRadius: 6)
                        .fixedSize()
                        .offset(x: min(hover.x + 8, max(proxy.size.width - 150, 0)), y: max(hover.y - 26, -22))
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func tooltip(at point: CGPoint, tops: [CGFloat], width: CGFloat) -> String? {
        guard let row = HeatmapGeometry.row(at: point.y, tops: tops, rowHeight: rowHeight),
              let column = HeatmapGeometry.column(at: point.x, width: width) else { return nil }
        let value = trail.value(row: rows.order[row], column: column)
        let time = trail.date(ofColumn: column).map { Self.clock.string(from: $0) } ?? "--"
        let label = rows.labels.indices.contains(row) ? rows.labels[row] : "\(row + 1)"
        return "\(label) · \(time) · " + (value.map { HUDFormat.value($0, unit: unit, fractionDigits: 0) } ?? "no data")
    }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// "10 cores. Performance cores 3 to 72 percent, efficiency cores 8 to 41 percent now."
    var spokenValue: String {
        let latest = trail.latest
        guard !latest.isEmpty else { return "no data yet" }
        let unitWord = HUDAccessibilityText.spokenUnit(unit)
        func span(_ idx: ArraySlice<Int>) -> String? {
            let v = idx.compactMap { latest.indices.contains($0) ? latest[$0] : nil }
            guard let lo = v.min(), let hi = v.max() else { return nil }
            return "\(Int(lo.rounded())) to \(Int(hi.rounded())) \(unitWord)"
        }
        var text = "\(latest.count) \(label == "Per-core load" ? "cores" : "rows")."
        if let b = rows.clusterBreak {
            if let p = span(rows.order[..<b]) { text += " Performance cores \(p)" }
            if let e = span(rows.order[b...]) { text += ", efficiency cores \(e)" }
            text += " now."
        } else if let all = span(rows.order[...]) {
            text += " \(all) now."
        }
        return text
    }
}
