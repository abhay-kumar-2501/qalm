import QalmCore
import SwiftUI

/// Pure layout for `DieMap` (spec 4.7): a 248 × 176 pt block schematic whose cell counts come
/// from the data, so it is right on other Apple silicon Macs too.
enum DieMapGeometry {
    static let size = CGSize(width: 248, height: 176)

    /// Columns and rows for `count` cells in `rows` rows (at least one column).
    static func grid(count: Int, rows: Int) -> (columns: Int, rows: Int) {
        guard count > 0 else { return (0, 0) }
        let r = max(1, min(rows, count))
        return (Int((Double(count) / Double(r)).rounded(.up)), r)
    }

    /// The cell frames of a block holding `count` cells in `rows` rows, inside `rect`.
    static func cells(count: Int, rows: Int, in rect: CGRect, gap: CGFloat = 3) -> [CGRect] {
        let g = grid(count: count, rows: rows)
        guard g.columns > 0 else { return [] }
        let w = (rect.width - gap * CGFloat(g.columns - 1)) / CGFloat(g.columns)
        let h = (rect.height - gap * CGFloat(g.rows - 1)) / CGFloat(g.rows)
        return (0..<count).map { i in
            let c = i % g.columns, r = i / g.columns
            return CGRect(x: rect.minX + CGFloat(c) * (w + gap), y: rect.minY + CGFloat(r) * (h + gap), width: w, height: h)
        }
    }

    /// Block frames (die-relative) by name.
    static let die = CGRect(x: 0, y: 0, width: 196, height: 160)
    static let performance = CGRect(x: 8, y: 8, width: 84, height: 72)
    static let efficiency = CGRect(x: 100, y: 8, width: 88, height: 72)
    static let gpu = CGRect(x: 8, y: 88, width: 112, height: 64)
    static let neural = CGRect(x: 128, y: 88, width: 60, height: 30)
    static let display = CGRect(x: 128, y: 122, width: 60, height: 30)
    static let dram = CGRect(x: 206, y: 8, width: 42, height: 56)
}

/// The SoC as a block schematic (spec 4.7). Core cells take the intensity of their core's load,
/// GPU cells the GPU utilisation, the Neural Engine and display engine blocks their power on
/// their range; DRAM is a separate chip beside the die. Temperatures sit bottom-left of their
/// block and take the state fill and symbol at caution or warning. Captioned "schematic, not to
/// scale". Each block is selectable.
struct DieMap: View {
    struct Block: Identifiable {
        var id: String
        var title: String
        var frame: CGRect
        /// Per-cell intensities 0…1; one value fills the whole block.
        var cells: [Double]
        var cellRows: Int
        var temperature: MetricModel? = nil
        var power: MetricModel? = nil
        /// What a click selects.
        var target: MetricID? = nil
    }

    var chip: String?
    var blocks: [Block]
    var selection: MetricID?
    var onSelect: (MetricID) -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in draw(&context) }
                    .accessibilityHidden(true)
                ForEach(blocks) { block in
                    blockLabel(block)
                }
            }
            .frame(width: DieMapGeometry.size.width, height: DieMapGeometry.size.height - 16)
            Text("\(chip ?? "SoC") · schematic, not to scale").font(.caption2).foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Die map, schematic")
    }

    private func draw(_ context: inout GraphicsContext) {
        let increased = contrast == .increased
        let ink = InstrumentInk.graduation(contrast)
        context.stroke(Path(roundedRect: DieMapGeometry.die, cornerRadius: 6), with: .color(ink), lineWidth: 1)
        for block in blocks {
            let shape = Path(roundedRect: block.frame, cornerRadius: 4)
            let state = block.temperature?.state ?? .normal
            if state == .caution { context.fill(shape, with: .color(.orange.opacity(0.35))) }
            else if state == .warning { context.fill(shape, with: .color(.red.opacity(0.40))) }
            context.stroke(shape, with: .color(ink), lineWidth: 1)
            let inner = CGRect(x: block.frame.minX + 4, y: block.frame.minY + 14, width: block.frame.width - 8,
                               height: block.frame.height - (block.temperature != nil ? 30 : 18))
            if block.cells.count > 1 {
                for (rect, f) in zip(DieMapGeometry.cells(count: block.cells.count, rows: block.cellRows, in: inner), block.cells) {
                    context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(IntensityRamp.color(f, increasedContrast: increased)))
                }
            } else if let f = block.cells.first {
                context.fill(Path(roundedRect: inner, cornerRadius: 2), with: .color(IntensityRamp.color(f, increasedContrast: increased)))
            }
            if let target = block.target, target == selection {
                context.stroke(Path(roundedRect: block.frame.insetBy(dx: -1.5, dy: -1.5), cornerRadius: 5), with: .color(.accentColor), lineWidth: 2)
            }
        }
    }

    private func blockLabel(_ block: Block) -> some View {
        let state = block.temperature?.state ?? .normal
        return ZStack(alignment: .topLeading) {
            Text(block.title).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                .padding(.leading, 4).padding(.top, 2)
            if let t = block.temperature, let v = t.reading?.value.number {
                HStack(spacing: 2) {
                    if state != .normal { Image(systemName: state.symbolName).foregroundStyle(state.color) }
                    Text(KitText.value(v, t.descriptor)).monospacedDigit()
                }
                .font(.caption2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(4)
            } else if let p = block.power, let v = p.reading?.value.number {
                Text(KitText.value(v, p.descriptor)).font(.caption2).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(4)
            }
        }
        .frame(width: block.frame.width, height: block.frame.height, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture { if let t = block.target { onSelect(t) } }
        .offset(x: block.frame.minX, y: block.frame.minY)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(block.title)
        .accessibilityValue(spoken(block))
        .accessibilityAddTraits(block.target == selection ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if let t = block.target { onSelect(t) } }
    }

    private func spoken(_ block: Block) -> String {
        var parts: [String] = []
        if let t = block.temperature, let v = t.reading?.value.number {
            parts.append(KitText.spoken(v, t.descriptor) + (t.state == .normal ? "" : ", \(t.state.rawValue)"))
        }
        if let p = block.power, let v = p.reading?.value.number { parts.append(KitText.spoken(v, p.descriptor)) }
        if block.cells.count > 1 {
            parts.append("\(block.cells.count) cells, " + block.cells.map { "\(Int(($0 * 100).rounded()))" }.joined(separator: ", ") + " percent")
        }
        return parts.isEmpty ? "no reading" : parts.joined(separator: ", ")
    }
}
