import QalmCore
import SwiftUI

/// Card header: `.subheadline.weight(.semibold)` secondary, sentence case, optional trailing caption.
struct ScaleCardHeader: View {
    var title: String
    var count: String?
    var trailing: String?

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            if let count {
                Text(count).font(.subheadline.monospacedDigit()).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            if let trailing {
                Text(trailing).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(height: 16)
    }
}

/// Contacts card (212 × 104): one row per contact with its force and share of the total.
struct ContactsCard: View {
    var contacts: [ScaleContact]
    var count: Int
    var centerOfPressure: String?
    var gain: Double
    var calibrated: Bool
    /// Replaces the empty-state text (the pressure-event engine knows no contacts).
    var note: String?

    static let size = CGSize(width: 212, height: 104)
    static let maxRows = 4

    var body: some View {
        let shares = ScaleContactMath.shares(contacts)
        VStack(alignment: .leading, spacing: 3) {
            ScaleCardHeader(title: "Contacts", count: note == nil ? "\(count)" : nil,
                            trailing: contacts.count > 1 ? centerOfPressure : nil)
            if contacts.isEmpty {
                Spacer(minLength: 0)
                Text(note ?? (count > 0 ? "Positions not reported" : "No contact"))
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else {
                let overflow = contacts.count > Self.maxRows
                let shown = overflow ? Self.maxRows - 1 : Self.maxRows
                ForEach(Array(contacts.prefix(shown).enumerated()), id: \.element.id) { index, contact in
                    row(index: index, contact: contact, share: shares[index])
                }
                if overflow {
                    Text("+ \(contacts.count - shown) more").font(.caption).foregroundStyle(.secondary).frame(height: 18)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .scaleCard(padding: 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Contacts")
        .accessibilityValue(spoken(shares))
    }

    private func row(index: Int, contact: ScaleContact, share: Double) -> some View {
        HStack(spacing: 6) {
            Text("\(index + 1)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 14, height: 14)
                .background(Color.accentColor, in: Circle())
            Text(String(format: "%.1f %@", contact.grams(gain: gain), calibrated ? "g" : "raw"))
                .font(.body.monospacedDigit())
                .frame(width: 66, alignment: .trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            ProgressView(value: min(max(share, 0), 1))
                .progressViewStyle(.linear)
                .tint(Color.accentColor)
                .controlSize(.small)
            Text(String(format: "%.0f%%", share * 100))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .trailing)
        }
        .frame(height: 18)
    }

    private func spoken(_ shares: [Double]) -> String {
        guard !contacts.isEmpty else { return count > 0 ? "\(count), positions not reported" : "None" }
        return contacts.enumerated().map { index, contact in
            String(format: "Contact %d, %.0f %@, %.0f percent", index + 1, contact.grams(gain: gain),
                   calibrated ? "grams" : "raw", shares[index] * 100)
        }.joined(separator: ". ")
    }
}

/// Signal card (212 × 83): the last 8 s of the net value, with gaps where contact was lost.
struct SignalCard: View {
    var trace: [Float]
    var lockGrams: Double?

    static let size = CGSize(width: 212, height: 83)
    static let plot = CGSize(width: 196, height: 53)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScaleCardHeader(title: "Signal", trailing: "8 s")
            SignalPlot(trace: trace, lockGrams: lockGrams)
                .frame(width: Self.plot.width, height: Self.plot.height)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .scaleCard(padding: 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Signal, last 8 seconds")
        .accessibilityValue(spoken)
    }

    private var spoken: String {
        guard let range = SignalTraceMath.range(trace) else { return "No data" }
        return String(format: "From %.1f to %.1f grams", range.lowerBound + 1, range.upperBound - 1)
    }
}

private struct SignalPlot: View {
    var trace: [Float]
    var lockGrams: Double?

    var body: some View {
        Canvas { context, size in
            guard let range = SignalTraceMath.range(trace) else {
                context.draw(Text("Waiting for a reading").font(.caption).foregroundStyle(.tertiary),
                             at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            let capacity = CGFloat(max(ScaleSession.traceCapacity - 1, 1))
            let offset = ScaleSession.traceCapacity - trace.count       // newest at the right edge
            let inset: CGFloat = 12          // room for the min and max captions
            func point(_ index: Int, _ value: Double) -> CGPoint {
                let x = CGFloat(index + offset) / capacity * (size.width - 4) + 2
                let t = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                return CGPoint(x: x, y: size.height - inset - CGFloat(t) * (size.height - 2 * inset))
            }
            // At most two hairlines.
            for fraction in [0.0, 1.0] {
                let y = size.height - inset - CGFloat(fraction) * (size.height - 2 * inset)
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(Color(nsColor: .separatorColor)), lineWidth: 0.5)
            }
            if let lockGrams, range.contains(lockGrams) {
                var lock = Path()
                let y = point(0, lockGrams).y
                lock.move(to: CGPoint(x: 0, y: y))
                lock.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(lock, with: .color(.indigo), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            var minPoint: (CGPoint, Double)?
            var maxPoint: (CGPoint, Double)?
            for segment in SignalTraceMath.segments(trace) {
                var path = Path()
                for (i, sample) in segment.enumerated() {
                    let p = point(sample.index, sample.value)
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    if minPoint == nil || sample.value < minPoint!.1 { minPoint = (p, sample.value) }
                    if maxPoint == nil || sample.value > maxPoint!.1 { maxPoint = (p, sample.value) }
                }
                if segment.count == 1, let only = segment.first {
                    let p = point(only.index, only.value)
                    path.addLine(to: CGPoint(x: p.x + 1, y: p.y))
                }
                context.stroke(path, with: .color(.accentColor),
                               style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            // Min and max captions at their points (BRAND 10.8).
            if let maxPoint, let minPoint, abs(maxPoint.1 - minPoint.1) >= 0.1 {
                context.draw(Text(Self.caption(maxPoint.1)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                             at: CGPoint(x: min(max(maxPoint.0.x, 18), size.width - 18), y: maxPoint.0.y - 1), anchor: .bottom)
                context.draw(Text(Self.caption(minPoint.1)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                             at: CGPoint(x: min(max(minPoint.0.x, 18), size.width - 18), y: minPoint.0.y + 1), anchor: .top)
            }
            // The live end.
            if let last = trace.last, last.isFinite {
                let p = point(trace.count - 1, Double(last))
                context.fill(Path(ellipseIn: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)), with: .color(.accentColor))
            }
        }
    }

    /// One decimal, never "-0.0".
    static func caption(_ value: Double) -> String {
        String(format: "%.1f", (value * 10).rounded() / 10 + 0.0)
    }
}
