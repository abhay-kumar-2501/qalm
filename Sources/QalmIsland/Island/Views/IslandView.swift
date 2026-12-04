import QalmCore
import SwiftUI

/// The panel's whole content: one pure-black shape, laid out from the top centre of the panel (on
/// a notched display that is the top of the screen, centred on the notch), morphing between the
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
        let outline = IslandShape(topRadius: shape.topRadius, bottomRadius: shape.bottomRadius, concaveTop: shape.concaveTop)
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
        case .wings(let wing, let strip):
            if let face = content.collapsedFace, let notch = geometry.notch {
                IslandWingsContent(face: face, badges: content.privacyBadges, wing: wing, strip: strip,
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
            IslandExpandedContent(face: content.expandedFace, actions: content.actions,
                                  topInset: geometry.notch?.height ?? 0,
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

/// Equal wings either side of the notch: the symbol on the left, the value on the right, and a
/// thin level bar under the notch for a volume or brightness readout.
struct IslandWingsContent: View {
    let face: IslandFace
    let badges: [IslandEntry]
    let wing: CGFloat
    let strip: CGFloat
    let ear: CGFloat
    let notch: CGSize
    let glyphs: Namespace.ID

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: ear)
                // As a live activity reads: the glyph hugs the outer edge of the left wing and the
                // value the outer edge of the right one, the notch between them.
                IslandSymbolView(face: face)
                    .matchedGeometryEffect(id: "glyph", in: glyphs)
                    .padding(.horizontal, IslandConstants.wingPadding)
                    .frame(width: wing, alignment: .leading)
                Color.clear.frame(width: notch.width)
                HStack(spacing: IslandText.detailGap) {
                    VStack(alignment: .trailing, spacing: -1) {
                        IslandValueView(value: face.value)
                        if let detail = face.detail { IslandDetailText(text: detail) }
                    }
                    ForEach(badges) { badge in IslandBadgeDot(tone: IslandFace(badge.activity).tone) }
                }
                .padding(.horizontal, IslandConstants.wingPadding)
                .frame(width: wing, alignment: .trailing)
                Color.clear.frame(width: ear)
            }
            .frame(height: notch.height)
            if let level = face.level, strip > 0 {
                IslandLevelBar(level: level)
                    .frame(width: notch.width + 2 * wing - 2 * IslandConstants.peekBottomRadius)
                    .frame(height: strip, alignment: .center)
                    .offset(y: -1)
            }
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
                IslandValueView(value: face.value).fixedSize()
                if let detail = face.detail { IslandDetailText(text: detail).fixedSize() }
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
            } else {
                Text(face.title).font(.system(size: IslandConstants.minimumFontSize, weight: .medium))
                    .foregroundStyle(IslandStyle.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            IslandValueView(value: face.value)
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
