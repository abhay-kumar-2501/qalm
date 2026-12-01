import QalmCore
import SwiftUI

/// Pure geometry for `LidView` (spec 4.13): a side profile with the hinge at the left end of the
/// base and the lid rotating up and back from lying on the base (0°) to 135°.
enum LidGeometry {
    static let maxAngle: Double = 135
    static let size = CGSize(width: 120, height: 84)
    /// The angle drawn for an open lid whose angle is unknown.
    static let unknownOpenAngle: Double = 70

    /// The angle clamped to 0…135, or nil for a missing or non-finite value.
    static func clamp(_ angle: Double?) -> Double? {
        guard let angle, angle.isFinite else { return nil }
        return min(max(angle, 0), maxAngle)
    }

    /// The hinge and the length of the base and lid for a canvas `size`. The length is the one at
    /// which a lid opened to 135° (leaning back past the hinge) still fits the width with
    /// `margin`, so the hinge sits right of the left edge by the lid's backward reach.
    static func layout(in size: CGSize = size, margin: CGFloat = 6) -> (hinge: CGPoint, length: CGFloat) {
        let back = CGFloat(-cos(maxAngle * .pi / 180))
        let length = min((size.width - 2 * margin) / (1 + back), size.height - 20)
        let hinge = CGPoint(x: margin + back * length, y: size.height - 14)
        return (hinge, length)
    }

    /// The free end of the lid for an angle: 0° lies along the base to the right, 90° is upright.
    static func lidEnd(hinge: CGPoint, length: CGFloat, angle: Double) -> CGPoint {
        let a = (clamp(angle) ?? 0) * .pi / 180
        return CGPoint(x: hinge.x + length * CGFloat(cos(a)), y: hinge.y - length * CGFloat(sin(a)))
    }

    /// What to draw: the angle (degrees) and the label. With a verified angle it is the angle and
    /// "112°"; without one only open or closed from the flag ("Closed" lies flat, "Open" is drawn
    /// at a nominal angle); nil with neither.
    static func pose(angle: Double?, closed: Bool?) -> (degrees: Double, label: String, verified: Bool)? {
        if let a = clamp(angle) {
            if closed == true, a < 1 { return (0, "Closed", true) }
            return (a, "\(Int(a.rounded()))°", true)
        }
        guard let closed else { return nil }
        return closed ? (0, "Closed", false) : (unknownOpenAngle, "Open", false)
    }
}

/// The lid in side profile (spec 4.13): 120 × 84 pt, the base as a line, the lid hinged at its
/// left end and rotated to `lid.angle` with an arc and the value ("112°"). Without an angle (an
/// unverified leaf) only open or closed from `lid.closed` shows; a closed lid lies on the base
/// and the label is "Closed".
///
/// The drawing selects `lid.angle` (or `lid.closed` when there is no angle); the open/closed tag
/// beside it selects `lid.closed`.
struct LidView: View {
    var angle: Double?
    var closed: Bool?
    var selected: MetricID?
    var onSelect: (MetricID) -> Void = { _ in }

    var body: some View {
        let pose = LidGeometry.pose(angle: angle, closed: closed)
        let drawingID: MetricID = angle != nil ? "lid.angle" : "lid.closed"
        VStack(alignment: .leading, spacing: 4) {
            if let pose {
                canvas(pose)
                    .frame(width: LidGeometry.size.width, height: LidGeometry.size.height)
                    .heroSelectable(selected == drawingID, spoken: spoken(pose)) { onSelect(drawingID) }
            }
            if let closed, angle != nil {
                TagLabel(closed ? "Lid closed" : "Lid open", tint: closed ? .muted : .accent)
                    .heroSelectable(selected == "lid.closed", spoken: closed ? "Lid closed" : "Lid open", cornerRadius: 8) {
                        onSelect("lid.closed")
                    }
            }
        }
    }

    private func spoken(_ pose: (degrees: Double, label: String, verified: Bool)) -> String {
        pose.verified && pose.label != "Closed" ? "Lid angle, \(pose.label.dropLast()) degrees" : "Lid, \(pose.label.lowercased())"
    }

    private func canvas(_ pose: (degrees: Double, label: String, verified: Bool)) -> some View {
        Canvas { context, size in
            let l = LidGeometry.layout(in: size)
            let end = LidGeometry.lidEnd(hinge: l.hinge, length: l.length, angle: pose.degrees)
            let baseEnd = CGPoint(x: l.hinge.x + l.length, y: l.hinge.y)

            var base = Path()
            base.move(to: l.hinge)
            base.addLine(to: baseEnd)
            context.stroke(base, with: .color(.secondary), style: StrokeStyle(lineWidth: 3, lineCap: .round))

            if pose.degrees > 2 {
                var arc = Path()
                arc.addArc(center: l.hinge, radius: 22, startAngle: .degrees(0), endAngle: .degrees(-pose.degrees), clockwise: true)
                context.stroke(arc, with: .color(.accentColor), lineWidth: 1)
            }

            var lid = Path()
            lid.move(to: l.hinge)
            lid.addLine(to: end)
            let style = pose.verified
                ? StrokeStyle(lineWidth: 3, lineCap: .round)
                : StrokeStyle(lineWidth: 3, lineCap: .round, dash: [5, 4])
            context.stroke(lid, with: .color(.accentColor), style: style)
            context.fill(Path(ellipseIn: CGRect(x: l.hinge.x - 2.5, y: l.hinge.y - 2.5, width: 5, height: 5)),
                         with: .color(.primary))

            let text = context.resolve(Text(pose.label).font(.caption).monospacedDigit().foregroundStyle(.primary))
            context.draw(text, at: CGPoint(x: l.hinge.x + l.length / 2, y: size.height - 1), anchor: .bottom)
        }
    }
}
