import QalmCore
import SwiftUI

/// The pad diagram (design spec 1.3), which is also the landing zone: the inert `LandingZone`
/// swallows every click and reports its centre, and canvases that ignore hit testing draw the
/// trackpad to true proportion with the current frame's contacts. Contact positions are only
/// drawn; nothing here stores them.
struct PadDiagram: View {
    var geometry: PadGeometry
    var contacts: [ScaleContact]
    var centerOfPressure: CGPoint?
    var phase: ScalePhase
    var pointerOutside: Bool
    var isFallback: Bool
    var relativeLevel: Double
    var gain: Double
    var calibrated: Bool
    /// The calibration wizard's to-scale coin, in millimetres.
    var ghostDiameter: Double?
    var ghostName: String?
    /// The wizard's tare step: the finger corner pulses once.
    var pulseCorner = false
    var screenPointsPerMillimeter: Double?
    var onPressure: (Int, Double) -> Void = { _, _ in }
    var onCenterChange: (CGPoint) -> Void = { _ in }

    @Environment(\.scaleInertRendering) private var inert
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cornerPulse = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if inert {
                Color.clear
            } else {
                LandingZone(onPressure: onPressure, onCenterChange: onCenterChange)
            }
            PadStaticLayer(geometry: geometry, caption: staticCaption, pointerOutside: pointerOutside,
                           ratioText: geometry.ratioText(screenPointsPerMillimeter: screenPointsPerMillimeter))
                .equatable()
                .allowsHitTesting(false)
            cornerHint
                .allowsHitTesting(false)
            if let ghostDiameter { ghost(ghostDiameter).allowsHitTesting(false) }
            if isFallback {
                fallback.allowsHitTesting(false)
            } else {
                PadLiveLayer(geometry: geometry, contacts: contacts, centerOfPressure: centerOfPressure,
                             gain: gain, calibrated: calibrated)
                    .allowsHitTesting(false)
            }
            if pointerOutside { banner.allowsHitTesting(false) }
        }
        .frame(width: PadGeometry.frame.width, height: PadGeometry.frame.height)
        .task(id: pulseCorner) {
            guard pulseCorner, !reduceMotion else { return }
            withAnimation(.easeOut(duration: 0.35)) { cornerPulse = true }
            try? await Task.sleep(for: .seconds(0.5))      // one-shot pulse
            withAnimation(.easeIn(duration: 0.45)) { cornerPulse = false }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Trackpad")
        .accessibilityValue(isFallback ? String(format: "Relative pressure %.2f", relativeLevel)
                            : PadGeometry.accessibilityValue(contacts, gain: gain, calibrated: calibrated))
        .accessibilityHint("Clicks inside do nothing.")
    }

    private var staticCaption: PadStaticLayer.Caption {
        if isFallback || ghostDiameter != nil { return .none }
        switch phase {
        case .tared: return .objectHere
        case .noContact: return .fingerHere
        default: return .none
        }
    }

    private var cornerHint: some View {
        let body = geometry.body
        let radius = 20 * geometry.k
        return Path { path in
            let corner = CGPoint(x: body.minX, y: body.maxY)
            path.move(to: corner)
            path.addLine(to: CGPoint(x: corner.x, y: corner.y - radius))
            path.addArc(center: corner, radius: radius, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
            path.closeSubpath()
        }
        .fill(Color.accentColor.opacity(cornerPulse ? 0.32 : 0.10))
        .clipShape(RoundedRectangle(cornerRadius: 3 * geometry.k, style: .continuous)
            .path(in: body))
    }

    private func ghost(_ diameter: Double) -> some View {
        let size = CGFloat(diameter) * geometry.k
        let centre = CGPoint(x: geometry.body.midX, y: geometry.body.midY)
        return ZStack {
            Circle()
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .background(Circle().fill(Color.accentColor.opacity(0.08)))
                .frame(width: size, height: size)
                .position(centre)
            Text(ghostName.map { "\($0), to scale" } ?? "To scale")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .position(x: centre.x, y: centre.y + max(size / 2, 16 * geometry.k) + 9)   // under the sweet spot
        }
    }

    private var fallback: some View {
        VStack(spacing: 6) {
            Text("Press in here").font(.callout).foregroundStyle(.secondary)
            Gauge(value: min(max(relativeLevel, 0), 1)) { EmptyView() }
                .gaugeStyle(.linearCapacity)
                .tint(Color.accentColor)
                .frame(width: 160)
        }
        .frame(width: PadGeometry.frame.width, height: PadGeometry.frame.height)
    }

    private var banner: some View {
        Label("Pointer outside. Clicks will land in the app below", systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.orange.opacity(0.14), in: Capsule())
            .frame(width: PadGeometry.frame.width)
            .padding(.top, geometry.body.minY + 6)
    }
}

/// Body, dot grid, centre cross, sweet spot, scale bar: redrawn only when its inputs change.
struct PadStaticLayer: View, Equatable {
    enum Caption: Equatable { case none, objectHere, fingerHere }
    var geometry: PadGeometry
    var caption: Caption
    var pointerOutside: Bool
    var ratioText: String?

    var body: some View {
        Canvas { context, _ in
            let body = geometry.body
            let k = geometry.k
            let shape = Path(roundedRect: body, cornerRadius: 3 * k, style: .continuous)
            context.fill(shape, with: .style(.quaternary))
            context.stroke(shape, with: pointerOutside ? .color(.orange) : .color(Color(nsColor: .separatorColor)),
                           lineWidth: pointerOutside ? 2 : 1)

            // Dot grid every 10 mm.
            let step = 10 * k
            var dots = Path()
            var x = body.minX + step
            while x < body.maxX - 1 {
                var y = body.minY + step
                while y < body.maxY - 1 {
                    dots.addEllipse(in: CGRect(x: x - 0.5, y: y - 0.5, width: 1, height: 1))
                    y += step
                }
                x += step
            }
            context.fill(dots, with: .color(.secondary.opacity(0.5)))

            // Centre cross.
            var cross = Path()
            cross.move(to: CGPoint(x: body.midX - 8, y: body.midY))
            cross.addLine(to: CGPoint(x: body.midX + 8, y: body.midY))
            cross.move(to: CGPoint(x: body.midX, y: body.midY - 8))
            cross.addLine(to: CGPoint(x: body.midX, y: body.midY + 8))
            context.stroke(cross, with: .style(.tertiary), lineWidth: 1)

            // Sweet spot: 44 × 32 mm.
            let spot = CGRect(x: body.midX - 22 * k, y: body.midY - 16 * k, width: 44 * k, height: 32 * k)
            context.stroke(Path(ellipseIn: spot), with: .style(.secondary),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            switch caption {
            case .objectHere:
                context.draw(Text("Object here").font(.caption2).foregroundStyle(.secondary),
                             at: CGPoint(x: body.midX, y: spot.maxY + 8))
            case .fingerHere:
                context.draw(Text("Finger here").font(.caption2).foregroundStyle(.secondary),
                             at: CGPoint(x: body.minX + 8, y: body.maxY - 26 * k), anchor: .leading)
            case .none:
                break
            }

            // Scale bar, bottom right.
            if geometry.knowsSize {
                let length = 10 * k
                let end = CGPoint(x: body.maxX - 10, y: body.maxY - 10)
                var bar = Path()
                bar.move(to: CGPoint(x: end.x - length, y: end.y))
                bar.addLine(to: end)
                bar.move(to: CGPoint(x: end.x - length, y: end.y - 3))
                bar.addLine(to: CGPoint(x: end.x - length, y: end.y + 3))
                bar.move(to: CGPoint(x: end.x, y: end.y - 3))
                bar.addLine(to: CGPoint(x: end.x, y: end.y + 3))
                context.stroke(bar, with: .style(.secondary), lineWidth: 1)
                let label = ratioText.map { "10 mm · \($0)" } ?? "10 mm"
                context.draw(Text(label).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                             at: CGPoint(x: end.x - length - 5, y: end.y), anchor: .trailing)
            }
        }
        .frame(width: PadGeometry.frame.width, height: PadGeometry.frame.height)
        .accessibilityHidden(true)
    }
}

/// The current frame's contacts: ellipses at scale, force rings, numbered tags, centre of pressure.
struct PadLiveLayer: View {
    var geometry: PadGeometry
    var contacts: [ScaleContact]
    var centerOfPressure: CGPoint?
    var gain: Double
    var calibrated: Bool

    var body: some View {
        Canvas { context, size in
            for (index, contact) in contacts.enumerated() {
                let point = geometry.point(x: contact.x, y: contact.y)
                let ellipse = geometry.ellipseSize(majorAxis: contact.majorAxis, minorAxis: contact.minorAxis)
                var local = context
                local.translateBy(x: point.x, y: point.y)
                local.rotate(by: .radians(-contact.angle))       // y is flipped on screen
                let rect = CGRect(x: -ellipse.width / 2, y: -ellipse.height / 2, width: ellipse.width, height: ellipse.height)
                local.fill(Path(ellipseIn: rect), with: .color(Color.accentColor.opacity(0.22)))
                local.stroke(Path(ellipseIn: rect), with: .color(.accentColor), lineWidth: 1.5)

                let ring = PadGeometry.ringRadius(ellipseRadius: max(ellipse.width, ellipse.height) / 2,
                                                  pressure: contact.pressure)
                context.stroke(Path(ellipseIn: CGRect(x: point.x - ring, y: point.y - ring, width: ring * 2, height: ring * 2)),
                               with: .color(Color.accentColor.opacity(0.7)), lineWidth: 1.5)

                // Tag and force, placed away from the nearest edges and the centre of pressure.
                let away = contacts.count > 1 ? centerOfPressure.map { geometry.point(x: Double($0.x), y: Double($0.y)) } : nil
                let tagCentre = geometry.labelCentre(for: point, ring: ring, awayFrom: away)
                let dx: CGFloat = tagCentre.x >= point.x - 0.5 ? 1 : -1
                context.fill(Path(ellipseIn: CGRect(x: tagCentre.x - 7, y: tagCentre.y - 7, width: 14, height: 14)),
                             with: .color(.accentColor))
                context.draw(Text("\(index + 1)").font(.caption2.weight(.semibold)).foregroundStyle(.white), at: tagCentre)
                let force = contact.grams(gain: gain)
                let text = Text(String(format: "%.1f %@", force, calibrated ? "g" : "raw"))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.primary)
                context.draw(text, at: CGPoint(x: tagCentre.x + dx * 10, y: tagCentre.y), anchor: dx > 0 ? .leading : .trailing)
            }
            if contacts.count > 1, let cop = centerOfPressure {
                let point = geometry.point(x: Double(cop.x), y: Double(cop.y))
                context.draw(Image(systemName: "plus.circle"), at: point)
                context.draw(Text("CoP").font(.caption2).foregroundStyle(.secondary),
                             at: CGPoint(x: point.x + 10, y: point.y), anchor: .leading)
            }
            _ = size
        }
        .frame(width: PadGeometry.frame.width, height: PadGeometry.frame.height)
        .accessibilityHidden(true)
    }
}

// MARK: Inert rendering (tests and snapshots)

private struct ScaleInertRenderingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True in offscreen renders: the diagram draws without its AppKit landing zone.
    var scaleInertRendering: Bool {
        get { self[ScaleInertRenderingKey.self] }
        set { self[ScaleInertRenderingKey.self] = newValue }
    }
}
