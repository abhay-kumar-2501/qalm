import AppKit
import QalmCore
import SwiftUI

// Spec card (spec 10.9): the shareable card. Model, chip, live gauges, battery health, uptime and
// SSD wear, rendered with `ImageRenderer` to a 1600 x 900 PNG. No identifiers on the card: a
// metric flagged `isIdentifying` is never read into it.

public struct SpecCardData: Equatable, Sendable {
    public struct Gauge: Equatable, Sendable, Identifiable {
        public var id: String
        public var label: String
        /// 0...1 position on the ring.
        public var fraction: Double
        public var text: String
    }

    public var title: String
    public var subtitle: String
    public var gauges: [Gauge]
    /// Label and value pairs under the gauges.
    public var facts: [(label: String, value: String)]

    public static func == (lhs: SpecCardData, rhs: SpecCardData) -> Bool {
        lhs.title == rhs.title && lhs.subtitle == rhs.subtitle && lhs.gauges == rhs.gauges
            && lhs.facts.map { "\($0.label)=\($0.value)" } == rhs.facts.map { "\($0.label)=\($0.value)" }
    }

    /// Every string the card prints, for tests that check it carries no identifier.
    public var printedText: [String] {
        [title, subtitle] + gauges.flatMap { [$0.label, $0.text] } + facts.flatMap { [$0.label, $0.value] }
    }

    /// Builds the card from the hub's latest readings (spec 10.9: model, chip, live gauges, battery
    /// health, uptime, SSD wear). Missing leaves leave their gauge or fact out.
    @MainActor public static func build(hub: any SensorHubProviding) -> SpecCardData {
        func reading(_ id: MetricID) -> (MetricReading, MetricDescriptor)? {
            guard let d = hub.descriptor(id), !d.isIdentifying, let r = hub.latest(id) else { return nil }
            return (r, d)
        }
        func text(_ id: MetricID) -> String? {
            reading(id).flatMap { $0.0.value.text }
        }
        func formatted(_ id: MetricID) -> String? {
            reading(id).map { MetricPresentation.copyText($0.0, descriptor: $0.1) }
        }
        func gauge(_ id: MetricID, label: String) -> Gauge? {
            guard let (r, d) = reading(id), let v = r.value.number else { return nil }
            let fraction = MetricPresentation.fraction(v, range: d.range) ?? (d.unit == .percent ? min(max(v / 100, 0), 1) : 0)
            return Gauge(id: id.rawValue, label: label, fraction: fraction, text: MetricPresentation.copyText(r, descriptor: d))
        }

        let model = text("system.model")
        let chip = text("system.chip")
        let os = text("system.osVersion")
        let title = chip ?? model ?? "This Mac"
        let subtitle = [model, os.map { "macOS \($0)" }].compactMap { $0 }.joined(separator: " · ")

        var facts: [(String, String)] = []
        if let v = formatted("battery.health") { facts.append(("Battery health", v)) }
        if let v = formatted("battery.cycles") { facts.append(("Charge cycles", v)) }
        if let r = reading("system.uptime"), let seconds = r.0.value.number {
            facts.append(("Uptime", uptimeText(seconds)))
        }
        if let v = formatted("storage.smart.percentUsed") { facts.append(("SSD wear", v)) }
        if let v = formatted("storage.smart.powerOnHours") { facts.append(("SSD power-on", v)) }

        let gauges = [gauge("cpu.load.total", label: "CPU"), gauge("gpu.utilization", label: "GPU"),
                      gauge("memory.pressure", label: "Memory"), gauge("thermal.soc.max", label: "SoC")].compactMap { $0 }
        return SpecCardData(title: title, subtitle: subtitle, gauges: gauges, facts: facts)
    }

    /// `3 d 4 h`, `4 h 12 min`, `12 min`.
    public static func uptimeText(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--" }
        let total = Int(seconds)
        let days = total / 86_400, hours = (total % 86_400) / 3600, minutes = (total % 3600) / 60
        if days > 0 { return "\(days) d \(hours) h" }
        if hours > 0 { return "\(hours) h \(minutes) min" }
        return "\(minutes) min"
    }
}

/// A calm ring gauge: a faint track and an arc. Static; it sweeps only through `HUDMotion`.
struct RingGauge: View {
    var fraction: Double
    var tint: HUDTint = .accent
    /// BRAND.md 10.8 arcs: a 3 pt round-capped stroke over a `lineStrong` track.
    var lineWidth: CGFloat = 3
    @Environment(\.hudRendering) private var rendering

    var body: some View {
        let a11y = rendering.accessibility
        let clamped = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        ZStack {
            Circle().stroke(HUDColor.line(a11y), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(tint.color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(HUDMotion.resolved(.sweep, for: a11y), value: clamped)
        .accessibilityHidden(true)
    }
}

/// The card, laid out on an 800 × 450 pt canvas; `SpecCardRenderer` renders it at 2x to 1600 × 900 px.
struct SpecCardView: View {
    static let size = CGSize(width: 800, height: 450)
    var data: SpecCardData

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 10) {
                HUDBrandMark(size: 22)
                Text(HUDHeader.displayTitle("Spec card"))
                    .font(HUDFont.label).tracking(HUDFont.labelTracking)
                    .foregroundStyle(HUDColor.textSecondary)
                Spacer()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(data.title).font(HUDFont.hero).foregroundStyle(HUDColor.textPrimary)
                if !data.subtitle.isEmpty {
                    Text(data.subtitle).font(HUDFont.body).foregroundStyle(HUDColor.textSecondary)
                }
            }
            HStack(spacing: 28) {
                ForEach(data.gauges) { gauge in
                    VStack(spacing: 8) {
                        RingGauge(fraction: gauge.fraction, lineWidth: 4)
                            .frame(width: 96, height: 96)
                            .overlay { Text(gauge.text).font(HUDFont.value).foregroundStyle(HUDColor.textPrimary) }
                        Text(HUDFormat.label(gauge.label)).font(HUDFont.label).tracking(HUDFont.labelTracking)
                            .foregroundStyle(HUDColor.textSecondary)
                    }
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            HStack(alignment: .top, spacing: 36) {
                ForEach(Array(data.facts.enumerated()), id: \.offset) { _, fact in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(HUDFormat.label(fact.label)).font(HUDFont.label).tracking(HUDFont.labelTracking)
                            .foregroundStyle(HUDColor.textSecondary)
                        Text(fact.value).font(HUDFont.value).foregroundStyle(HUDColor.textPrimary)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(40)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(HUDColor.panel)
    }
}

@MainActor public enum SpecCardRenderer {
    /// Pixels of the PNG (spec 10.9).
    public static let pixelSize = CGSize(width: 1600, height: 900)

    /// Renders the card at 2x. Returns nil when SwiftUI cannot produce an image.
    public static func png(for data: SpecCardData, rendering: HUDRendering = .standard) -> Data? {
        let renderer = ImageRenderer(content: SpecCardView(data: data).environment(\.hudRendering, rendering))
        renderer.scale = pixelSize.width / SpecCardView.size.width
        guard let image = renderer.cgImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .png, properties: [:])
    }

    public static func fileName(date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "qalm-spec-card-\(formatter.string(from: date)).png"
    }
}
