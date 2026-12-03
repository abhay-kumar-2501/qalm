import QalmCore
import SwiftUI

/// The panel's whole content: one pure-black shape, laid out from the top center of the panel (on
/// a notched display that is the top of the screen, centered on the notch), morphing between the
/// notch, the collapsed readout and the expanded view, with the content inside fading in after it.
struct IslandView: View {
    let display: IslandDisplayModel
    let stage: IslandStage
    @Environment(\.hudRendering) private var rendering
    @Namespace private var glyphs

    private var reduceMotion: Bool { rendering.accessibility.reduceMotion }

    var body: some View {
        ZStack(alignment: .top) {
            if stage.shown {
                if reduceMotion {
                    island.id(stage.revision).transition(.opacity)
                } else {
                    island.transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
    }

    private var island: some View {
        let shape = stage.shape
        let outline = IslandShape(topRadius: shape.topRadius, bottomRadius: shape.bottomRadius, concaveTop: shape.concaveTop,
                                  neckMinX: shape.neck?.minX ?? 0,
                                  neckWidth: shape.neck?.width ?? shape.size.width,
                                  neckHeight: shape.neck?.height ?? shape.size.height)
        return outline
            .fill(IslandStyle.fill)
            .shadow(color: .black.opacity(shape.shadow ? IslandConstants.shadowOpacity : 0),
                    radius: shape.shadow ? IslandConstants.shadowRadius : 0, y: shape.shadow ? 3 : 0)
            .overlay(alignment: .top) {
                content
                    .frame(width: shape.size.width, height: shape.size.height, alignment: .top)
                    .clipShape(outline)
            }
            .frame(width: shape.size.width, height: shape.size.height)
            .contentShape(outline)
            .onTapGesture { stage.onTap?() }
            // Unequal wings: the shape sits off the panel's center by what it is off the notch's.
            .offset(x: shape.centerOffset - stage.panelOffset)
    }

    // MARK: Content

    private var faceKey: String {
        let content = display.content
        if let primary = content.presentation.primary { return primary.id }
        if content.fallbackText != nil { return "readout" }
        return content.pinnedMetric == nil ? "idle" : "pinned"
    }

    @ViewBuilder private var content: some View {
        let content = display.content
        let geometry = display.geometry
        switch stage.mode {
        case .closed:
            Color.clear
        case .wings(let wings):
            if let face = content.collapsedFace, let notch = geometry.notch {
                IslandWingsContent(face: face, badges: content.privacyBadges, wings: wings,
                                   ear: stage.shape.topRadius, notch: notch.size, glyphs: glyphs)
                    .id("wings." + faceKey)
                    .transition(.islandContent(reduceMotion: reduceMotion))
            }
        case .below:
            if let face = content.collapsedFace {
                Group {
                    if let notch = geometry.notch {
                        IslandBelowContent(face: face, width: stage.shape.size.width, ear: stage.shape.topRadius,
                                           notchHeight: notch.height, glyphs: glyphs)
                    } else {
                        IslandPillContent(face: face, badges: content.privacyBadges, glyphs: glyphs)
                    }
                }
                .id("below." + faceKey)
                .transition(.islandContent(reduceMotion: reduceMotion))
            }
        case .expanded:
            IslandExpandedContent(face: content.expandedFace, actions: content.actions, trayRows: content.trayRows,
                                  idleReadout: content.idleReadout,
                                  topInset: geometry.notch.map { max($0.height, geometry.bandHeight) } ?? 0,
                                  ear: geometry.usesPill ? 0 : stage.shape.topRadius,
                                  width: stage.shape.size.width, glyphs: glyphs)
                .id("expanded." + faceKey)
                .transition(.islandContent(reduceMotion: reduceMotion))
        }
    }

    private var accessibilityText: String {
        guard let face = display.content.collapsedFace else { return "Island" }
        return "Island: \(face.title)"
    }
}

/// Wings either side of the notch (round 2 H): as a live activity reads, the symbol hugs the outer
/// edge of the left wing and the value the outer edge of the right one, the notch between them;
/// with room on one side only, both share that wing; or the symbol alone. A thin level bar runs
/// under the notch for a volume or brightness readout.
struct IslandWingsContent: View {
    let face: IslandFace
    let badges: [IslandEntry]
    let wings: IslandWings
    let ear: CGFloat
    let notch: CGSize
    let glyphs: Namespace.ID

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: ear)
                wing(width: wings.left, alignment: .leading) { leftContent }
                Color.clear.frame(width: notch.width)
                wing(width: wings.right, alignment: .trailing) { rightContent }
                Color.clear.frame(width: ear)
            }
            .frame(height: notch.height)
            if let level = face.level, wings.strip > 0 {
                IslandLevelBar(level: level)
                    .frame(width: max(0, notch.width + wings.left + wings.right + 2 * ear - 2 * IslandConstants.peekBottomRadius))
                    .frame(height: wings.strip, alignment: .center)
                    .offset(y: -1)
            }
        }
    }

    @ViewBuilder private func wing(width: CGFloat, alignment: Alignment,
                                   @ViewBuilder content: () -> some View) -> some View {
        if width > 0 {
            content()
                .padding(.horizontal, IslandConstants.wingPadding)
                .frame(width: width, alignment: alignment)
                .clipped()
        }
    }

    private var symbol: some View {
        IslandSymbolView(face: face).matchedGeometryEffect(id: "glyph", in: glyphs)
    }

    private var value: some View {
        HStack(spacing: IslandText.detailGap) {
            VStack(alignment: .trailing, spacing: -1) {
                IslandValueView(value: face.value, size: wings.fontSize)
                if let detail = face.detail { IslandDetailText(text: detail) }
            }
            ForEach(badges) { badge in IslandBadgeDot(tone: IslandFace(badge.activity).tone) }
        }
    }

    @ViewBuilder private var leftContent: some View {
        switch wings.layout {
        case .split, .symbol(onLeft: true): symbol
        case .left: HStack(spacing: IslandConstants.symbolGap) { symbol; value }
        case .right, .symbol(onLeft: false): EmptyView()
        }
    }

    @ViewBuilder private var rightContent: some View {
        switch wings.layout {
        case .split: value
        case .right: HStack(spacing: IslandConstants.symbolGap) { symbol; value }
        case .symbol(onLeft: false): symbol
        case .left, .symbol(onLeft: true): EmptyView()
        }
    }
}

/// The content under the notch when the wings have no room: symbol, level bar or title, value.
struct IslandBelowContent: View {
    let face: IslandFace
    let width: CGFloat
    let ear: CGFloat
    let notchHeight: CGFloat
    let glyphs: Namespace.ID

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchHeight)
            HStack(spacing: 8) {
                IslandSymbolView(face: face)
                    .matchedGeometryEffect(id: "glyph", in: glyphs)
                if let level = face.level {
                    IslandLevelBar(level: level).frame(minWidth: 24, maxWidth: .infinity)
                } else if case .none = face.value {
                    Text(face.title).font(IslandStyle.valueFont()).foregroundStyle(IslandStyle.primary).lineLimit(1)
                }
                if face.level == nil { Spacer(minLength: 0) }
                // No `.fixedSize()`: a value too long for the strip is cut, never spills out (E#5).
                IslandValueView(value: face.value).layoutPriority(1)
                if let detail = face.detail { IslandDetailText(text: detail) }
            }
            .padding(.horizontal, ear + 12)
            .frame(height: IslandConstants.belowStrip - 2, alignment: .center)
        }
    }
}

/// The pill on a display without a notch: symbol left, value right.
struct IslandPillContent: View {
    let face: IslandFace
    let badges: [IslandEntry]
    let glyphs: Namespace.ID

    var body: some View {
        HStack(spacing: 8) {
            IslandSymbolView(face: face)
                .matchedGeometryEffect(id: "glyph", in: glyphs)
            if let level = face.level {
                IslandLevelBar(level: level).frame(minWidth: 40, maxWidth: .infinity)
            } else if let title = face.pillTitle {
                // Only a label that says more than the value: never the same text twice (B7).
                Text(title).font(.system(size: IslandConstants.minimumFontSize, weight: .medium))
                    .foregroundStyle(IslandStyle.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            IslandValueView(value: face.pillValue)
            if let detail = face.detail { IslandDetailText(text: detail) }
            ForEach(badges) { badge in IslandBadgeDot(tone: IslandFace(badge.activity).tone) }
        }
        .padding(.horizontal, 12)
        .frame(height: IslandConstants.pillHeight)
    }
}

/// The expanded Island: the primary activity only (symbol, title, value, one subtitle line, a level
/// bar when it has one) and at most three native buttons.
struct IslandExpandedContent: View {
    let face: IslandFace?
    let actions: [IslandQuickAction]
    var trayRows: [IslandTrayRow] = []
    /// The menu bar readout that moved to the Island (or the pinned metric), whatever is primary.
    var idleReadout: String?
    let topInset: CGFloat
    let ear: CGFloat
    let width: CGFloat
    let glyphs: Namespace.ID

    private typealias C = IslandConstants

    var body: some View {
        VStack(alignment: .leading, spacing: C.expandedGap) {
            Color.clear.frame(height: max(0, topInset - C.expandedGap))
            header
                .frame(minHeight: C.expandedHeaderHeight + (face?.subtitle == nil ? 0 : C.expandedSubtitleHeight))
            if let extra = face?.extraLine {
                Text(extra)
                    .font(.system(size: C.minimumFontSize).monospacedDigit())
                    .foregroundStyle(IslandStyle.secondary)
                    .lineLimit(1)
                    .frame(height: C.expandedSubtitleHeight)
            }
            if let level = face?.level {
                IslandLevelBar(level: level, height: 4)
                    .frame(height: C.expandedBarHeight)
            }
            if let idleReadout {
                Label(idleReadout, systemImage: "gauge.with.dots.needle.50percent")
                    .font(.system(size: C.minimumFontSize).monospacedDigit())
                    .foregroundStyle(IslandStyle.secondary)
                    .lineLimit(1)
                    .frame(height: C.expandedSubtitleHeight)
            }
            if !trayRows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(trayRows) { row in IslandTrayRowView(row: row) }
                }
            }
            if !actions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(actions) { action in
                        Button(action: action.run) {
                            Label(action.title, systemImage: action.symbol)
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: C.expandedActionsHeight)
            }
        }
        .padding(.horizontal, ear + C.expandedPadding)
        .frame(width: width, alignment: .topLeading)
    }

    @ViewBuilder private var header: some View {
        let face = self.face ?? IslandFace(symbol: "calendar", tone: .plain, value: .none,
                                           title: Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
        HStack(spacing: 10) {
            IslandSymbolView(face: face, size: face.battery == nil ? 15 : 16)
                .matchedGeometryEffect(id: "glyph", in: glyphs)
                .frame(width: 32, height: 32)
                .background(Circle().fill(IslandStyle.symbolBackground).opacity(face.battery == nil ? 1 : 0))
            VStack(alignment: .leading, spacing: 2) {
                Text(face.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(IslandStyle.primary)
                    .lineLimit(1)
                if let subtitle = face.subtitle {
                    if face.isNotice {
                        // A notice's message: secondary text that wraps, never truncated to one line.
                        Text(subtitle)
                            .font(.system(size: C.messageFontSize))
                            .foregroundStyle(IslandStyle.secondary)
                            .lineLimit(C.maxMessageLines)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    } else {
                        Text(subtitle)
                            .font(.system(size: C.minimumFontSize))
                            .foregroundStyle(IslandStyle.secondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: face.isNotice ? 0 : 8)
            if face.isNotice {
                EmptyView()                                      // the value slot stays empty for notices
            } else if self.face == nil {
                Text(Date(), style: .time).font(IslandStyle.valueFont(18)).foregroundStyle(IslandStyle.primary)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: IslandText.detailGap) {
                    IslandValueView(value: face.value, size: 18)
                    if let detail = face.detail, face.subtitle == nil { IslandDetailText(text: detail) }
                }
            }
        }
    }
}

/// Secondary text after a value: time to full or remaining, in monospaced digits.
struct IslandDetailText: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: IslandConstants.minimumFontSize, weight: .medium).monospacedDigit())
            .foregroundStyle(IslandStyle.secondary)
            .lineLimit(1)
    }
}

/// One other running activity in the expanded Island: symbol, title, value and its actions (B8).
struct IslandTrayRowView: View {
    let row: IslandTrayRow

    var body: some View {
        HStack(spacing: 8) {
            IslandSymbolView(face: row.face, size: IslandConstants.minimumFontSize + 1)
                .frame(width: 20)
            Text(row.face.title)
                .font(.system(size: IslandConstants.messageFontSize, weight: .medium))
                .foregroundStyle(IslandStyle.primary)
                .lineLimit(1)
            Spacer(minLength: 6)
            IslandValueView(value: row.face.value, size: IslandConstants.messageFontSize, color: IslandStyle.secondary)
            ForEach(row.actions) { action in
                Button(action: action.run) {
                    Label(action.title, systemImage: action.symbol).lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .frame(height: IslandConstants.trayRowHeight)
        .accessibilityElement(children: .contain)
    }
}
