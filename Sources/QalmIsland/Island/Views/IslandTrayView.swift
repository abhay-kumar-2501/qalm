import QalmCore
import SwiftUI

/// The expanded tray (spec 6.1): the primary in full, a tick ruler, the other ongoing
/// activities, four status tiles and the quick actions. Its height is fixed by
/// `IslandTrayLayout`, so the window is an exact rectangle.
struct IslandTrayView: View {
    let display: IslandDisplayModel
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let layout = display.trayLayout
        let content = display.content
        let a11y = rendering.accessibility
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: HUDMetrics.radiusIsland,
                                           bottomTrailingRadius: HUDMetrics.radiusIsland, style: .continuous)
        VStack(alignment: .leading, spacing: IslandTrayLayout.gap) {
            header(content.presentation.primary)
                .frame(height: IslandTrayLayout.headerHeight)
            if let primary = content.presentation.primary {
                ForEach(Array(detailLines(primary).prefix(layout.detailLines).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(HUDFont.micro)
                        .foregroundStyle(HUDColor.secondaryText(a11y))
                        .lineLimit(1)
                        .frame(height: IslandTrayLayout.detailLineHeight)
                }
            }
            HUDTickRuler()
                .frame(height: IslandTrayLayout.rulerHeight)
            if layout.showsOthers {
                othersLine(content.presentation.trayRows)
                    .frame(height: IslandTrayLayout.otherLineHeight)
            }
            tiles(content.tiles)
                .frame(height: IslandTrayLayout.tilesHeight)
            if layout.showsActions {
                actions(content.actions)
                    .frame(height: IslandTrayLayout.actionsHeight)
            }
        }
        .padding(IslandTrayLayout.padding)
        .frame(width: display.geometry.tray(height: layout.height).width, height: layout.height, alignment: .topLeading)
        .background(shape.fill(HUDColor.void))
        .overlay(scanlines.clipShape(shape))
        .overlay(shape.strokeBorder(HUDColor.line(a11y), lineWidth: HUDMetrics.hairline).opacity(a11y.increaseContrast ? 1 : 0))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Island tray")
        // The morph: the tray grows down from the notch with the Island spring; under Reduce
        // Motion `resolved` gives a fade and there is no scale. It runs once per opening.
        .opacity(shown ? 1 : 0)
        .scaleEffect(x: 1, y: shown || a11y.reduceMotion ? 1 : Self.collapsedScale, anchor: .top)
        .onAppear { reveal(display.expanded) }
        .onChange(of: display.expanded) { _, expanded in reveal(expanded) }
    }

    /// Vertical scale the tray starts from when it opens.
    static let collapsedScale: CGFloat = 0.85
    @State private var shown = false

    private func reveal(_ expanded: Bool) {
        guard expanded else {
            shown = false   // the window is ordered out at once; nothing to animate
            return
        }
        withAnimation(HUDMotion.resolved(.island, for: rendering.accessibility)) { shown = true }
    }

    /// The primary's subtitle, then its rows joined into one line.
    func detailLines(_ entry: IslandEntry) -> [String] {
        var lines: [String] = []
        if let subtitle = entry.activity.subtitle, !subtitle.isEmpty { lines.append(subtitle) }
        if !entry.activity.rows.isEmpty {
            lines.append(entry.activity.rows.map { "\($0.label) \($0.value)" }.joined(separator: " · "))
        }
        return lines
    }

    @ViewBuilder private func header(_ primary: IslandEntry?) -> some View {
        HStack(spacing: 8) {
            if let primary {
                IslandActivityGlyphView(glyph: primary.activity.glyph, size: IslandConstants.glyphSize + 4)
                Text(HUDFormat.label(primary.activity.title))
                    .font(HUDFont.label).tracking(HUDFont.labelTracking)
                    .foregroundStyle(HUDColor.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                IslandReadoutView(readout: primary.activity.readout, count: primary.count, font: HUDFont.value)
            } else {
                HUDBrandMark(size: IslandConstants.glyphSize)
                Text(HUDFormat.label("All quiet"))
                    .font(HUDFont.label).tracking(HUDFont.labelTracking)
                    .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
                Spacer()
            }
        }
    }

    private func othersLine(_ rows: [IslandEntry]) -> some View {
        HStack(spacing: 12) {
            ForEach(rows) { entry in
                HStack(spacing: 4) {
                    IslandActivityGlyphView(glyph: entry.activity.glyph, size: 10)
                    Text(entry.activity.title)
                        .font(HUDFont.micro)
                        .foregroundStyle(HUDColor.secondaryText(rendering.accessibility))
                        .lineLimit(1)
                    IslandReadoutView(readout: compact(entry.activity.readout), font: HUDFont.micro)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// Level bars are too tall for the others line; show them as a percentage.
    private func compact(_ readout: ActivityReadout) -> ActivityReadout {
        if case .level(let level) = readout { return .text(HUDFormat.value((level * 100).rounded(), unit: .percent)) }
        return readout
    }

    private func tiles(_ tiles: [IslandTile]) -> some View {
        HStack(spacing: 4) {
            ForEach(tiles) { tile in
                VStack(alignment: .leading, spacing: 2) {
                    Text(tile.label)
                        .font(HUDFont.micro).tracking(HUDFont.labelTracking)
                        .foregroundStyle(HUDColor.textTertiary)
                    HStack(spacing: 2) {
                        if let glyph = tile.state?.glyph {
                            Text(glyph).font(HUDFont.micro).foregroundStyle(HUDColor.state(tile.state ?? .normal))
                        }
                        Text(tile.value)
                            .font(HUDFont.body).monospacedDigit()
                            .foregroundStyle(tile.state.map { $0 == .normal ? HUDColor.textPrimary : HUDColor.state($0) }
                                             ?? HUDColor.textPrimary)
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                }
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
                    .strokeBorder(HUDColor.line(rendering.accessibility), lineWidth: HUDMetrics.hairline))
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// Centred, so the tray's rounded bottom corners never clip a button.
    private func actions(_ actions: [IslandQuickAction]) -> some View {
        HStack(spacing: 6) {
            Spacer(minLength: 0)
            ForEach(actions) { action in
                Button {
                    action.run()
                } label: {
                    Label(action.title, systemImage: action.symbol)
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                }
                .buttonStyle(HUDButtonStyle(.secondary))
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var scanlines: some View {
        if rendering.showsScanlines {
            Canvas { context, size in
                var path = Path()
                var y: CGFloat = 0
                while y < size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += HUDMetrics.scanlineSpacing
                }
                context.stroke(path, with: .color(HUDColor.textPrimary.opacity(HUDMetrics.scanlineOpacity)),
                               lineWidth: HUDMetrics.hairline)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
