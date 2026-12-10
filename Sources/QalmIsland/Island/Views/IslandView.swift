import QalmCore
import SwiftUI

/// The panel's whole content, laid out from the top center of the panel (on a notched display that
/// is the top of the screen, centered on the notch). The live panel draws the black shape and
/// clips the content with Core Animation (`IslandMorphLayers`); `drawsShape` draws both here
/// instead, for still renders.
struct IslandView: View {
    let display: IslandDisplayModel
    let stage: IslandStage
    var drawsShape = true
    @Environment(\.hudRendering) private var rendering
    @Namespace private var glyphs

    private var reduceMotion: Bool { rendering.accessibility.reduceMotion }

    var body: some View {
        ZStack(alignment: .top) {
            if stage.shown { island.transition(.opacity) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.islandNowPlaying, display.content.nowPlaying)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint(accessibilityHint)
    }

    private var island: some View {
        let shape = stage.shape
        let outline = IslandShape(spec: shape)
        return ZStack(alignment: .top) {
            if drawsShape { outline.fill(IslandStyle.fill) }
            content
                // Hover affordance: the content grows slightly (inside the shape, which stays
                // exactly the bezel's size); a click opens the details.
                .scaleEffect(display.hovered ? IslandConstants.hoverContentScale : 1, anchor: .top)
                .animation(IslandMotion.value(reduceMotion: reduceMotion), value: display.hovered)
                .modifier(IslandStillClip(outline: outline, notch: display.geometry.notch?.size, enabled: drawsShape))
        }
        .frame(width: shape.size.width, height: shape.size.height, alignment: .top)
        .contentShape(outline)
        .onTapGesture { stage.onTap?() }
    }

    // MARK: Content

    private var faceKey: String { Self.faceKey(display.content) }

    /// The identity of the content drawn: a new key plays the entrance. The plug transient's key
    /// carries its direction, so reversing within its 2.5 s plays the other entrance.
    static func faceKey(_ content: IslandContentModel) -> String {
        if let primary = content.presentation.primary {
            guard primary.id == "power.plug" else { return primary.id }
            return primary.id + (IslandPowerSource.isConnect(primary.activity) ? ".connect" : ".disconnect")
        }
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
            if let face = content.collapsedFace, let pieces = content.wingContent, let notch = geometry.notch {
                IslandWingsContent(face: face, pieces: pieces, badges: content.privacyBadges, wings: wings,
                                   notch: notch.size, bottomRadius: stage.shape.bottomRadius, glyphs: glyphs,
                                   meter: content.meter)
                    .frame(width: stage.shape.size.width, height: stage.shape.size.height, alignment: .top)   // kept while it leaves
                    .id("wings." + faceKey)
                    .transition(contentTransition)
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
                .frame(width: stage.shape.size.width, height: stage.shape.size.height, alignment: .top)   // kept while it leaves
                .id("below." + faceKey)
                .transition(contentTransition)
            }
        case .bezel(let bezel):
            if let notch = geometry.notch {
                // One identity for the whole bar: events arriving while it is out update it in place.
                IslandBezelContent(face: content.bezelFace, line: content.bezelLine, bezel: bezel,
                                   notchWidth: notch.width, action: content.bezelAction, meter: content.meter,
                                   glyphs: glyphs, onOpenDetails: stage.onOpenDetails)
                    .frame(width: stage.shape.size.width, height: stage.shape.size.height, alignment: .top)   // kept while it leaves
                    .id("bezel")
                    .transition(contentTransition)
            }
        case .expanded(_, let side, _):
            let width = geometry.expandedShapeWidth(side: side)
            IslandExpandedContent(face: content.expandedFace, actions: content.actions, trayRows: content.trayRows,
                                  readout: content.expandedReadout,
                                  layout: content.expandedLayout(topInset: geometry.expandedTopInset, shapeWidth: width,
                                                                 ear: geometry.expandedEar),
                                  ear: geometry.expandedEar, width: width, glyphs: glyphs)
                .frame(width: stage.shape.size.width, height: stage.shape.size.height, alignment: .top)   // kept while it leaves
                .id("expanded." + faceKey)
                .transition(contentTransition)
        }
    }

    /// The content's entrance: the blur fade (a cross-fade under Reduce Motion) when the shape
    /// morphs with an animation; none when it was put back without one (after unlock or wake an
    /// unchanged state does not play its entrance again).
    private var contentTransition: AnyTransition {
        stage.animatesContent ? .islandContent(reduceMotion: reduceMotion) : .identity
    }

    /// The closed Island opens only on a click: say so when there is something to act on.
    private var accessibilityHint: String {
        let hasActions = !(display.content.presentation.primary?.activity.actions.isEmpty ?? true)
        return hasActions && !display.mode.isExpanded ? "Click for details" : ""
    }

    private var accessibilityText: String {
        guard let face = display.content.collapsedFace else { return "Island" }
        return "Island: \(face.spokenSummary)"
    }
}

/// Wings either side of the notch (round 2 H): as a live activity reads, the leading piece hugs the
/// outer edge of the left wing and the trailing piece the outer edge of the right one, the notch
/// between them; with room on one side only, both share that wing; or the leading piece alone. A
/// thin level bar runs under the notch for a volume or brightness readout. Every piece is framed at
/// the width the planner budgeted for it (`pieces`, V1), so it always fits its wing.
struct IslandWingsContent: View {
    let face: IslandFace
    let pieces: IslandWingContent
    let badges: [IslandEntry]
    let wings: IslandWings
    let notch: CGSize
    /// The shape's bottom radius: the level bar stays clear of its corners.
    let bottomRadius: CGFloat
    let glyphs: Namespace.ID?
    var meter: AudioLevelMeter?

    /// Where each wing's content goes, in the shape's own coordinates (origin top-left): the two
    /// regions beside the cutout, mirror images of each other about the shape's center (B3, A1).
    static func regions(wings: IslandWings, notch: CGSize) -> (left: CGRect, right: CGRect) {
        let left = CGRect(x: wings.ear, y: 0, width: wings.left, height: notch.height)
        let right = CGRect(x: wings.ear + wings.left + notch.width, y: 0, width: wings.right, height: notch.height)
        return (left, right)
    }

    var body: some View {
        let regions = Self.regions(wings: wings, notch: notch)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: regions.left.minX)
                wing(width: regions.left.width, alignment: .leading) { leftContent }
                Color.clear.frame(width: regions.right.minX - regions.left.maxX)
                wing(width: regions.right.width, alignment: .trailing) { rightContent }
                Color.clear.frame(width: wings.ear)
            }
            .frame(height: notch.height)
            if let level = face.level, wings.strip > 0 {
                let width = notch.width + 2 * (wings.side + wings.ear)
                IslandLevelBar(level: level, label: face.title)
                    .frame(width: max(0, width - 2 * bottomRadius))
                    .frame(height: wings.strip, alignment: .center)
                    .offset(y: -1)
            }
        }
    }

    @ViewBuilder private func wing(width: CGFloat, alignment: Alignment,
                                   @ViewBuilder content: () -> some View) -> some View {
        if width > 0 {
            content()
                .padding(.horizontal, wings.padding)
                .frame(width: width, alignment: alignment)
                .clipped()
        }
    }

    /// One piece at its budgeted width.
    @ViewBuilder private func piece(_ piece: IslandWingPiece, width: CGFloat) -> some View {
        switch piece {
        case .glyph where face.level != nil && wings.glyphSize >= IslandConstants.wingFontSize:
            // A level: the glyph (and the device's name) then the press mark, in the width planned for both.
            HStack(spacing: IslandConstants.levelMarkGap) {
                glyphPiece(width: width - IslandConstants.levelMarkSlot - IslandConstants.levelMarkGap)
                IslandLevelMarkView(mark: face.levelMark, size: wings.fontSize)
            }
            .frame(width: width, alignment: .leading)
        case .glyph:
            glyphPiece(width: width)
        case .value:
            value.fixedSize(horizontal: true, vertical: false).frame(width: width, alignment: .trailing)
        case .waveform:
            HStack(spacing: IslandText.detailGap) {
                IslandWaveformView(meter: meter, bundleID: face.appBundleID, playing: face.playing, appName: face.title,
                               detailKey: face.mediaKey)
                ForEach(badges) { badge in IslandBadgeDot(tone: IslandFace(badge.activity).tone) }
            }
            .frame(width: width, alignment: .trailing)
        }
    }

    @ViewBuilder private func glyphPiece(width: CGFloat) -> some View {
        if let device = face.wingDevice, wings.glyphSize >= IslandConstants.wingFontSize {
                // A volume readout on another output: the glyph, then the device's short name.
                HStack(spacing: IslandConstants.symbolGap) {
                    IslandSymbolView(face: face, size: wings.glyphSize).islandGlyph(glyphs)
                    Text(device)
                        .font(.system(size: IslandConstants.minimumFontSize, weight: .medium))
                        .foregroundStyle(IslandStyle.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                .frame(width: width)
            } else {
                IslandSymbolView(face: face, size: wings.glyphSize).islandGlyph(glyphs).frame(width: width)
            }
    }

    private var leading: some View { piece(pieces.leading, width: pieces.leadingWidth(glyphSize: wings.glyphSize)) }
    private var trailing: some View { piece(pieces.trailing, width: pieces.trailingWidth(compact: wings.compact)) }

    private var value: some View {
        HStack(spacing: IslandText.detailGap) {
            if let level = face.level {
                // Volume and brightness: the value in the levels' rounded teal face, its level
                // bar right under it, both tracking every key press in place.
                VStack(alignment: .trailing, spacing: IslandConstants.wingLevelBarGap) {
                    IslandValueView(value: face.value, size: wings.fontSize, color: IslandStyle.levelTint, rounded: true)
                    IslandLevelBar(level: level, height: IslandConstants.wingLevelBarHeight, label: face.title,
                                   tint: IslandStyle.levelTint)
                }
            } else {
                plainValue
            }
            ForEach(badges) { badge in IslandBadgeDot(tone: IslandFace(badge.activity).tone) }
        }
    }

    private var plainValue: some View {
        VStack(alignment: .trailing, spacing: -1) {
            if face.batteryEntrance == .charge, let percent = face.battery?.percent {
                IslandChargeCount(percent: percent, size: wings.fontSize)
            } else {
                IslandValueView(value: face.value, size: wings.fontSize)
            }
            if let detail = face.detail { IslandDetailText(text: detail) }
        }
    }

    @ViewBuilder private var leftContent: some View {
        switch wings.layout {
        case .split, .symbol(onLeft: true): leading
        case .symbol(onLeft: false): Color.clear
        }
    }

    @ViewBuilder private var rightContent: some View {
        switch wings.layout {
        case .split: trailing
        case .symbol(onLeft: false): leading
        case .symbol(onLeft: true): Color.clear   // the equal, empty right wing keeps the notch centered
        }
    }
}

/// The content under the notch when the wings have no room: symbol, level bar or title, value.
struct IslandBelowContent: View {
    let face: IslandFace
    let width: CGFloat
    let ear: CGFloat
    let notchHeight: CGFloat
    let glyphs: Namespace.ID?

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: notchHeight)
            HStack(spacing: 8) {
                // A cover in the 20 pt strip at the size just under the wing's (17 pt).
                IslandSymbolView(face: face, size: face.showsCover ? IslandConstants.wingFontSize - 1 : IslandConstants.wingFontSize)
                    .islandGlyph(glyphs)
                if let level = face.level {
                    IslandLevelBar(level: level, label: face.title).frame(minWidth: 24, maxWidth: .infinity)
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
    let glyphs: Namespace.ID?

    var body: some View {
        HStack(spacing: 8) {
            IslandSymbolView(face: face)
                .islandGlyph(glyphs)
            if let level = face.level {
                IslandLevelBar(level: level, label: face.title).frame(minWidth: 40, maxWidth: .infinity)
            } else if let title = face.pillTitle() {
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

/// The expanded Island: the primary activity (symbol, title, value, its subtitle or wrapped
/// message, a level bar when it has one), the readout, other running activities and at most three
/// native buttons. Every row is framed at the height `layout` gives it, after the same gaps, so
/// the shape the controller sized from `layout` fits the content exactly (V4).
struct IslandExpandedContent: View {
    let face: IslandFace?
    let actions: [IslandQuickAction]
    var trayRows: [IslandTrayRow] = []
    /// The readout line (`IslandContentModel.expandedReadout`).
    var readout: String?
    let layout: IslandExpandedLayout
    let ear: CGFloat
    let width: CGFloat
    var glyphs: Namespace.ID?
    @Environment(\.islandNowPlaying) private var nowPlaying

    private typealias C = IslandConstants

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: layout.topInset + C.expandedTopPadding)
            header.frame(height: layout.header)
            if let height = layout.extraLine, let extra = face?.extraLine {
                row(height) {
                    Text(extra)
                        .font(Font(IslandText.lineFont as CTFont))
                        .foregroundStyle(IslandStyle.secondary)
                        .lineLimit(1)
                }
            }
            if layout.bar, let level = face?.level {
                row(C.expandedBarHeight) { IslandLevelBar(level: level, height: 4, label: face?.title ?? "Level") }
            }
            if let height = layout.readoutLine, let readout {
                row(height) {
                    Label(readout, systemImage: "gauge.with.dots.needle.50percent")
                        .font(Font(IslandText.lineFont as CTFont))
                        .foregroundStyle(IslandStyle.secondary)
                        .lineLimit(1)
                }
            }
            if layout.trayRows > 0, !trayRows.isEmpty {
                row(CGFloat(min(layout.trayRows, C.maxTrayRows)) * C.trayRowHeight) {
                    VStack(spacing: 0) {
                        ForEach(trayRows.prefix(C.maxTrayRows)) { row in IslandTrayRowView(row: row) }
                    }
                }
            }
            if layout.actions, !actions.isEmpty {
                row(C.expandedActionsHeight) {
                    if let key = face?.mediaKey, let nowPlaying, IslandContentModel.isTransportOnly(actions) {
                        // Music: the track's progress and the player's own buttons.
                        IslandMusicControlsRow(nowPlaying: nowPlaying, key: key)
                    } else {
                        HStack(spacing: 8) {
                            ForEach(actions) { action in IslandActionButton(action: action) }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
            Color.clear.frame(height: C.expandedPadding)
        }
        .padding(.horizontal, ear + C.expandedPadding)
        .frame(width: width, alignment: .topLeading)
    }

    /// One row after the gap above it, framed at its layout height.
    private func row(_ height: CGFloat, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: C.expandedGap)
            content().frame(maxWidth: .infinity, alignment: .leading).frame(height: height)
        }
    }

    @ViewBuilder private var header: some View {
        let face = self.face ?? IslandFace(symbol: "calendar", tone: .plain, value: .none,
                                           title: Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
        // Music: the cover, or the playing app's icon, fills the symbol's square (large, no backing
        // circle). The cover's side at `expandedSymbolFrame - 9` is the 32 pt frame, as the
        // icon's at `expandedSymbolFrame - 5`.
        let largeIcon = face.waveform && face.mediaKey.map { key in
            let detail = nowPlaying?.detail(for: key)
            return IslandMusicCover.canDraw(bundleID: detail?.bundleID ?? face.appBundleID ?? key, art: detail?.art)
        } == true
        let largeSize = C.expandedSymbolFrame - (face.showsCover ? 9 : 5)
        HStack(spacing: C.expandedSymbolSpacing) {
            IslandSymbolView(face: face, size: largeIcon ? largeSize : (face.battery == nil ? 15 : 16))
                .islandGlyph(glyphs)
                .frame(width: C.expandedSymbolFrame, height: C.expandedSymbolFrame)
                .background(Circle().fill(IslandStyle.symbolBackground).opacity(face.battery == nil && !largeIcon ? 1 : 0))
            VStack(alignment: .leading, spacing: 2) {
                if face.waveform {
                    // The track (when known) over "artist · app"; each scrolls only when it does not
                    // fit (a long or right-to-left title too).
                    let detail = face.mediaKey.flatMap { nowPlaying?.detail(for: $0) }
                    IslandMarqueeText(text: IslandMusicCardText.title(detail: detail, app: face.title),
                                      font: IslandText.titleFont)
                    if let line = IslandMusicCardText.subtitle(detail: detail, app: face.title, fallback: face.subtitle) {
                        IslandMarqueeText(text: line, font: IslandText.subtitleFont, color: IslandStyle.secondary)
                    }
                } else {
                    Text(face.title)
                        .font(Font(IslandText.titleFont as CTFont))
                        .foregroundStyle(IslandStyle.primary)
                        .lineLimit(1)
                }
                if let subtitle = face.subtitle, !face.waveform {
                    if face.isNotice {
                        // A notice's message: secondary text that wraps, never truncated to one line.
                        Text(subtitle)
                            .font(Font(IslandText.messageFont as CTFont))
                            .foregroundStyle(IslandStyle.secondary)
                            .lineLimit(C.maxMessageLines)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    } else {
                        Text(subtitle)
                            .font(Font(IslandText.subtitleFont as CTFont))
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

/// A native button for an action in the expanded Island: its title alone when it has no symbol
/// (a notice's, V3), filled for a notice's primary action or a toggle that is on (V5), and read
/// out as On or Off when it is a toggle.
struct IslandActionButton: View {
    let action: IslandQuickAction
    var size: ControlSize = .small

    var body: some View {
        styled
            .controlSize(size)
            .accessibilityValue(Text(stateText))
    }

    @ViewBuilder private var styled: some View {
        if action.isFilled {
            Button(action: action.run) { label }.buttonStyle(.borderedProminent)
        } else {
            Button(action: action.run) { label }.buttonStyle(.bordered)
        }
    }

    @ViewBuilder private var label: some View {
        if let symbol = action.symbol {
            Label(action.title, systemImage: symbol).lineLimit(1)
        } else {
            Text(action.title).lineLimit(1)
        }
    }

    private var stateText: String {
        guard let on = action.isOn else { return "" }
        return on ? "On" : "Off"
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
/// The symbol sits in a column as wide as the header's, so the titles line up with its title.
struct IslandTrayRowView: View {
    let row: IslandTrayRow

    var body: some View {
        HStack(spacing: IslandConstants.expandedSymbolSpacing) {
            IslandSymbolView(face: row.face, size: IslandConstants.minimumFontSize + 1)
                .frame(width: IslandConstants.expandedSymbolFrame)
            Text(row.face.title)
                .font(.system(size: IslandConstants.messageFontSize, weight: .medium))
                .foregroundStyle(IslandStyle.primary)
                .lineLimit(1)
            Spacer(minLength: 6)
            IslandValueView(value: row.face.value, size: IslandConstants.messageFontSize, color: IslandStyle.secondary)
            ForEach(row.actions) { action in IslandActionButton(action: action, size: .mini) }
        }
        .frame(height: IslandConstants.trayRowHeight)
        .accessibilityElement(children: .contain)
    }
}

/// A still render's clip: the content inside the outline and out of the cutout (B3). The live panel
/// masks with the morph's own layer instead, frame-locked to the fill.
private struct IslandStillClip: ViewModifier {
    let outline: IslandShape
    let notch: CGSize?
    let enabled: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.clipShape(outline).islandNotchClip(notch)
        } else {
            content
        }
    }
}
