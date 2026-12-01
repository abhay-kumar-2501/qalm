import QalmCore
import SwiftUI

/// The `IslandWings` window's content: the black wings beside the notch with their glyphs, the
/// fillets that join the notch to the open tray, and the Peek tab. Click-through by construction
/// (its window ignores the mouse). Everything is laid out in the window's own coordinates.
struct IslandWingsView: View {
    let display: IslandDisplayModel
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let geometry = display.geometry
        if let window = geometry.wingsWindowFrame, let notch = geometry.notch {
            let plan = display.plan
            let span = geometry.wingSpan(left: plan.leftWidth, right: plan.rightWidth) ?? notch
            let local = IslandGeometry.local(span, in: window)
            let notchLocal = IslandGeometry.local(notch, in: window)
            let content = display.content
            let animation = HUDMotion.resolved(.island, for: rendering.accessibility)
            let tray = geometry.tray(height: display.trayLayout.height)
            let joinsTray = display.expanded && span.width < tray.width
            let radius = min(HUDMetrics.radiusPanel, notch.height / 2)

            ZStack(alignment: .topLeading) {
                // Body: notch + wings, one black shape.
                UnevenRoundedRectangle(bottomLeadingRadius: joinsTray ? 0 : radius,
                                       bottomTrailingRadius: joinsTray ? 0 : radius, style: .continuous)
                    .fill(HUDColor.void)
                    .frame(width: local.width, height: local.height + (joinsTray ? notch.minY - geometry.bandBottom : 0))
                    .offset(x: local.minX, y: local.minY)

                if joinsTray {
                    IslandFillets(span: local, bandBottom: window.maxY - geometry.bandBottom,
                                  radius: IslandConstants.fillet)
                        .fill(HUDColor.void)
                }

                if let left = plan.left {
                    wingContent(width: left.width) {
                        if left.role == .badgeDot, let primary = content.presentation.primary {
                            IslandBadgeDot(tint: primary.activity.glyph.tint)
                        } else if let primary = content.presentation.primary {
                            IslandActivityGlyphView(glyph: primary.activity.glyph).islandPresence(primary)
                        } else {
                            IslandIdleGlyphView(glyph: content.leftGlyph, content: content)
                        }
                    }
                    .offset(x: notchLocal.minX - left.width, y: notchLocal.minY)
                }

                if let right = plan.right {
                    wingContent(width: right.width) {
                        if right.role == .badgeDot, let primary = content.presentation.primary {
                            IslandBadgeDot(tint: primary.activity.glyph.tint)
                        } else if let primary = content.presentation.primary {
                            HStack(spacing: 4) {
                                IslandReadoutView(readout: primary.activity.readout, count: primary.count)
                                ForEach(content.presentation.badges) { badge in
                                    IslandBadgeDot(tint: badge.activity.glyph.tint)
                                }
                            }
                        } else if let text = content.fallbackText {
                            Text(text).font(HUDFont.micro).monospacedDigit()
                                .foregroundStyle(HUDColor.textPrimary)
                                .lineLimit(1).minimumScaleFactor(0.6)
                        } else {
                            IslandIdleGlyphView(glyph: content.rightGlyph, content: content)
                        }
                    }
                    .offset(x: notchLocal.maxX, y: notchLocal.minY)
                }

                if plan.peek, let peek = geometry.peek, let primary = content.presentation.primary {
                    let peekLocal = IslandGeometry.local(peek, in: window)
                    HStack(spacing: 6) {
                        IslandActivityGlyphView(glyph: primary.activity.glyph).islandPresence(primary)
                        IslandReadoutView(readout: primary.activity.readout, count: primary.count)
                    }
                    .frame(width: peekLocal.width, height: peekLocal.height)
                    .background(UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius,
                                                       style: .continuous).fill(HUDColor.void))
                    .offset(x: peekLocal.minX, y: peekLocal.minY)
                    .transition(.opacity)
                }
            }
            .frame(width: window.width, height: window.height, alignment: .topLeading)
            .animation(animation, value: plan)
            .animation(animation, value: display.expanded)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityText)
        }
    }

    private func wingContent<Content: View>(width: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(width: width, height: display.geometry.notch?.height ?? 0)
            .clipped()
    }

    private var accessibilityText: String {
        guard let primary = display.content.presentation.primary else { return "Island" }
        return "Island: \(primary.activity.title)"
    }
}

/// Two concave 8 pt fillets at the outer bottom corners of the wing span, curving from the band's
/// bottom edge up into the span's sides, so the black shape flows into the tray below.
struct IslandFillets: Shape {
    let span: CGRect
    /// The band's bottom edge in window coordinates (y down).
    let bandBottom: CGFloat
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let y = bandBottom
        // Left.
        path.move(to: CGPoint(x: span.minX - radius, y: y))
        path.addLine(to: CGPoint(x: span.minX, y: y))
        path.addLine(to: CGPoint(x: span.minX, y: y - radius))
        path.addQuadCurve(to: CGPoint(x: span.minX - radius, y: y), control: CGPoint(x: span.minX, y: y))
        path.closeSubpath()
        // Right.
        path.move(to: CGPoint(x: span.maxX + radius, y: y))
        path.addLine(to: CGPoint(x: span.maxX, y: y))
        path.addLine(to: CGPoint(x: span.maxX, y: y - radius))
        path.addQuadCurve(to: CGPoint(x: span.maxX + radius, y: y), control: CGPoint(x: span.maxX, y: y))
        path.closeSubpath()
        return path
    }
}

/// The pill on a display without a notch: one capsule with the glyph left and the readout right,
/// or the idle glyphs when `island.pillWhenIdle` keeps it on screen.
struct IslandPillView: View {
    let display: IslandDisplayModel
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let content = display.content
        HStack(spacing: 8) {
            if let primary = content.presentation.primary {
                IslandActivityGlyphView(glyph: primary.activity.glyph).islandPresence(primary)
                Spacer(minLength: 4)
                IslandReadoutView(readout: primary.activity.readout, count: primary.count)
                ForEach(content.presentation.badges) { badge in
                    IslandBadgeDot(tint: badge.activity.glyph.tint)
                }
            } else {
                IslandIdleGlyphView(glyph: content.leftGlyph, content: content)
                Spacer(minLength: 4)
                if let text = content.fallbackText {
                    Text(text).font(HUDFont.micro).monospacedDigit().foregroundStyle(HUDColor.textPrimary)
                        .lineLimit(1).minimumScaleFactor(0.6)
                } else {
                    IslandIdleGlyphView(glyph: content.rightGlyph, content: content)
                }
            }
        }
        .padding(.horizontal, HUDMetrics.cardPadding)
        .frame(width: IslandConstants.pillWidth, height: IslandConstants.pillHeight)
        .background(Capsule().fill(HUDColor.void))
        .overlay(Capsule().strokeBorder(HUDColor.line(rendering.accessibility), lineWidth: HUDMetrics.hairline))
        .animation(HUDMotion.resolved(.island, for: rendering.accessibility), value: content.presentation.primary?.id)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(content.presentation.primary.map { "Island: \($0.activity.title)" } ?? "Island")
    }
}
