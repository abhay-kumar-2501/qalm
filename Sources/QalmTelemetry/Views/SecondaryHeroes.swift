import QalmCore
import SwiftUI

// The heroes of the pages that are not Overview, Battery & power, Thermal or CPU & GPU (spec 5.2):
// Memory, Storage, Network, Peripherals, Display, Audio & capture, Input & lid, System, Security.
// Every hero draws every metric of `TelemetryLayout.claimed(by:)` that the catalogue has, as a
// selectable part (tap selects it, the selected part wears the accent ring), and draws nothing
// for a metric that is missing.

/// The hero at the top of a page whose hero is built from the kit's secondary instruments.
struct SecondaryPageHero: View {
    var model: TelemetryModel

    var body: some View {
        switch model.page.category {
        case .memory?: MemoryPageHero(model: model)
        case .storage?: StoragePageHero(model: model)
        case .connectivity?: NetworkPageHero(model: model)
        case .display?: DisplayPageHero(model: model)
        case .input?: InputPageHero(model: model)
        case .system?: SystemPageHero(model: model)
        case .security?: SecurityPageHero(model: model)
        case .peripherals?: PeripheralsPageHero(model: model)
        case .audioCapture?: AudioPageHero(model: model)
        default: EmptyView()
        }
    }
}

// MARK: - Pure helpers

/// Number and speech formatting shared by the heroes.
enum HeroFormat {
    /// A number as VoiceOver should say it: the value and the spoken unit, with the SI prefix
    /// spelled out for byte, bit and hertz units ("1.2 gigabytes", "3.4 megabytes per second").
    static func spokenParts(_ number: Double, _ d: MetricDescriptor) -> (value: String, unit: String) {
        guard number.isFinite else { return ("no reading", "") }
        let unit = HUDAccessibilityText.spokenUnit(d.unit)
        switch d.unit {
        case .bytes, .bytesPerSecond, .bitsPerSecond, .hertz:
            let prefixes = ["", "kilo", "mega", "giga", "tera", "peta"]
            var scaled = number
            var index = 0
            while abs(scaled) >= 1000, index < prefixes.count - 1 {
                scaled /= 1000
                index += 1
            }
            let digits = index == 0 ? d.fractionDigits : abs(scaled) >= 100 ? 0 : abs(scaled) >= 10 ? 1 : 2
            return (String(format: "%.\(digits)f", scaled), prefixes[index] + unit)
        default:
            return (TelemetryFormat.value(number, unit: .none, fractionDigits: d.fractionDigits,
                                    signed: MetricPresentation.isSigned(d)), unit)
        }
    }

    /// "2 d 4 h", "3 h 12 min", "12 min", "Under 1 min".
    static func span(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--" }
        let total = Int(seconds.rounded(.down))
        let days = total / 86_400, hours = (total % 86_400) / 3600, minutes = (total % 3600) / 60
        if days > 0 { return "\(days) d \(hours) h" }
        if hours > 0 { return "\(hours) h \(minutes) min" }
        return minutes > 0 ? "\(minutes) min" : "Under 1 min"
    }

    /// The range a level scale uses: the descriptor's, else 0…100 for percent and 0…1 otherwise.
    static func levelRange(_ d: MetricDescriptor) -> ClosedRange<Double> {
        d.range ?? (d.unit == .percent ? 0...100 : 0...1)
    }

    /// A 0–100 percentage from a brightness-like value: ratios (0–1) are scaled up.
    static func percent(_ value: Double, _ d: MetricDescriptor) -> Double {
        if d.unit == .ratio || (d.unit != .percent && (d.range?.upperBound ?? 100) <= 1) { return value * 100 }
        return value
    }
}

/// The memory pressure level (`memory.pressureLevel`) as a state: "Normal", "Warning", "Critical",
/// or a number 1, 2, 4.
enum PressureLevel {
    static func resolve(_ value: MetricValue?) -> (word: String, state: MetricState)? {
        switch value {
        case .text(let s)?:
            let lower = s.lowercased()
            let word = s.trimmingCharacters(in: .whitespaces)
            if lower.contains("critical") || lower.contains("urgent") { return (word, .warning) }
            if lower.contains("warn") { return (word, .caution) }
            if lower.contains("normal") { return (word, .normal) }
            return nil
        case .number(let n)?:
            if n >= 4 { return ("Critical", .warning) }
            if n >= 2 { return ("Warning", .caution) }
            if n >= 1 { return ("Normal", .normal) }
            return nil
        default:
            return nil
        }
    }
}

/// Pure geometry for the memory composition bar.
enum CompositionGeometry {
    /// Each value's share of the bar. The whole is `total` when it covers the parts, else their
    /// sum (parts that add up to more than the total never overflow the bar). Negative and
    /// non-finite values are zero.
    static func fractions(_ values: [Double], total: Double?) -> [Double] {
        let clean = values.map { $0.isFinite && $0 > 0 ? $0 : 0 }
        let sum = clean.reduce(0, +)
        let whole = max(sum, (total?.isFinite ?? false) ? total! : 0)
        guard whole > 0 else { return clean.map { _ in 0 } }
        return clean.map { $0 / whole }
    }
}

/// Pure geometry for the uptime bar.
enum UptimeGeometry {
    /// The awake share of the uptime, 0…1; nil without both or when the uptime is not positive.
    static func awakeFraction(uptime: Double?, awake: Double?) -> Double? {
        guard let uptime, let awake, uptime.isFinite, awake.isFinite, uptime > 0 else { return nil }
        return min(max(awake / uptime, 0), 1)
    }
}

/// How a posture leaf reads: good, needs attention, bad, or no verdict (unknown values stay neutral).
enum SecurityPosture {
    enum Verdict: Equatable { case good, attention, bad, neutral }

    /// The leaves whose being off is a warning; for the others it is a caution.
    static let critical: Set<MetricID> = ["security.sip", "security.fileVault", "security.gatekeeper", "security.secureBoot"]

    /// Decides tolerantly from a flag, a number or the words of a text ("Enabled", "Off", "On
    /// (block all incoming)", "Not configured", "Full Security", "Version 5377").
    static func verdict(id: MetricID, value: MetricValue?) -> Verdict {
        let bad: Verdict = critical.contains(id) ? .bad : .attention
        guard let value else { return .neutral }
        switch value {
        case .flag(let on): return on ? .good : bad
        case .number(let n): return n != 0 ? .good : bad
        case .vector: return .neutral
        case .text(let s):
            if id == "security.xprotectVersion" { return .neutral }
            let tokens = s.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            guard !tokens.isEmpty else { return .neutral }
            let partial: Set<String> = ["custom", "partial", "reduced", "medium", "permissive"]
            if tokens.contains(where: partial.contains) { return .attention }
            let negative: Set<String> = ["disabled", "off", "not", "none", "no", "false", "inactive", "unprotected"]
            if tokens.contains(where: negative.contains) { return bad }
            let positive: Set<String> = ["enabled", "on", "yes", "true", "active", "full", "secure", "destination",
                                         "destinations", "protected"]
            if tokens.contains(where: positive.contains) { return .good }
            return .neutral
        }
    }

    /// The state a badge carries; nil for neutral.
    static func state(_ verdict: Verdict) -> MetricState? {
        switch verdict {
        case .good: .normal
        case .attention: .caution
        case .bad: .warning
        case .neutral: nil
        }
    }

    /// The word on the badge: the text as the probe wrote it, "On" / "Off" for a flag.
    static func word(_ value: MetricValue?, descriptor: MetricDescriptor) -> String {
        switch value {
        case .flag(let on)?: on ? "On" : "Off"
        case .text(let s)?: s.trimmingCharacters(in: .whitespaces)
        case .number(let n)?: TelemetryFormat.value(n, unit: descriptor.unit, fractionDigits: descriptor.fractionDigits)
        default: "Unknown"
        }
    }
}

// MARK: - Reading the model

/// Reads what the heroes need from the model: metrics are looked up in the sampler (nil when the
/// catalogue does not have them), selection goes through `TelemetryModel`.
@MainActor struct HeroReader {
    var model: TelemetryModel

    func metric(_ id: MetricID) -> MetricModel? { model.sampler.model(for: id) }
    func hasAny(_ ids: [MetricID]) -> Bool { ids.contains { metric($0)?.reading != nil } }
    func value(_ id: MetricID) -> MetricValue? { metric(id)?.reading?.value }
    func number(_ id: MetricID) -> Double? { value(id)?.number }
    func samples(_ id: MetricID) -> [MetricSample] { metric(id)?.samples ?? [] }
    func selected(_ id: MetricID) -> Bool { model.selection == id }
    func select(_ id: MetricID) { model.select(id) }

    /// A truthy reading as a Bool (flags, non-zero numbers, text other than the quiet words).
    func flag(_ id: MetricID) -> Bool? { value(id).map { MetricPresentation.isTruthy($0) } }

    /// The value as the card prints it: the number with its unit, the text, ON or OFF; nil
    /// without a reading. Identifying values stay masked until selected.
    func formatted(_ id: MetricID) -> String? {
        guard let m = metric(id), let reading = m.reading else { return nil }
        if m.descriptor.isIdentifying, !selected(id) { return "••••" }
        if case .number(let n) = reading.value { return KitText.value(n, m.descriptor) }
        return m.text
    }

    /// "Title, 3.4 megabytes per second, caution" (the label overrides the title).
    func spoken(_ id: MetricID, label: String? = nil) -> String {
        guard let m = metric(id) else { return label ?? id.rawValue }
        let title = label ?? m.descriptor.title
        guard let reading = m.reading else { return "\(title), no reading" }
        if m.descriptor.isIdentifying, !selected(id) { return "\(title), hidden. Select to reveal." }
        if case .number(let n) = reading.value {
            let parts = HeroFormat.spokenParts(n, m.descriptor)
            return HUDAccessibilityText.phrase(label: title, value: parts.value, unit: parts.unit, state: m.state)
        }
        return HUDAccessibilityText.phrase(label: title, value: m.text, unit: "", state: m.state == .normal ? nil : m.state)
    }

    func mirrorReadout(_ id: MetricID, label: String, symbol: String? = nil) -> MirrorTrend.Readout? {
        formatted(id).map { MirrorTrend.Readout(id: id, label: label, value: $0, spoken: spoken(id, label: label), symbol: symbol) }
    }
}

// MARK: - Shared parts

/// A titled card with an optional trailing part in the header.
struct HeroPanel<Trailing: View, Content: View>: View {
    var title: String
    var trailing: Trailing
    var content: Content
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ title: String, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                trailing
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .nativeCard()
        .contrastStroke(contrast)
    }
}

extension HeroPanel where Trailing == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(title, trailing: { EmptyView() }, content: content)
    }
}

/// One metric as a selectable label and value (a compact readout).
struct MetricReadout: View {
    var reader: HeroReader
    var id: MetricID
    var label: String? = nil
    var symbol: String? = nil
    var emphasis: Bool = false

    var body: some View {
        if let m = reader.metric(id), m.reading != nil, let text = reader.formatted(id) {
            let state = m.state
            VStack(alignment: .leading, spacing: 1) {
                Text(label ?? m.descriptor.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 4) {
                    if state != .normal {
                        Image(systemName: state.symbolName).font(.subheadline).foregroundStyle(state.color)
                    } else if let symbol {
                        Image(systemName: symbol).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(text)
                        .font(emphasis ? .title2.weight(.semibold) : .body.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(state == .normal ? Color.primary : state.color)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .heroSelectable(reader.selected(id), spoken: reader.spoken(id, label: label)) { reader.select(id) }
        }
    }
}

/// A level metric as one selectable part: its label and value over a `ScaleBar`.
struct ScaleReadout: View {
    var reader: HeroReader
    var id: MetricID
    var label: String

    var body: some View {
        if let m = reader.metric(id), let v = m.reading?.value.number, let text = reader.formatted(id) {
            let state = m.state
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    if state != .normal {
                        Image(systemName: state.symbolName).font(.subheadline).foregroundStyle(state.color)
                    }
                    Text(text).font(.body.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(state == .normal ? Color.primary : state.color)
                }
                ScaleBar(value: v, descriptor: m.descriptor, samples: m.samples, range: HeroFormat.levelRange(m.descriptor),
                         showsLabels: true, label: label)
            }
            .heroSelectable(reader.selected(id), spoken: reader.spoken(id, label: label)) { reader.select(id) }
        }
    }
}

/// An on or off metric as a chip ("Muted", "Not muted").
struct FlagChip: View {
    var reader: HeroReader
    var id: MetricID
    var on: String
    var off: String
    var symbols: (on: String, off: String)? = nil

    var body: some View {
        if let isOn = reader.flag(id) {
            HStack(spacing: 4) {
                if let symbols {
                    Image(systemName: isOn ? symbols.on : symbols.off).font(.caption).foregroundStyle(.secondary)
                }
                TagLabel(isOn ? on : off, tint: isOn ? .accent : .muted)
            }
            .heroSelectable(reader.selected(id), spoken: isOn ? on : off, cornerRadius: 8) { reader.select(id) }
        }
    }
}

/// A text-log metric as an event list in a selectable container.
struct EventListPanel: View {
    var reader: HeroReader
    var id: MetricID
    var title: String
    var limit: Int = 8

    var body: some View {
        if let m = reader.metric(id), m.reading != nil {
            HeroPanel(title) {
                EventList(rows: EventLines.rows(m.reading?.value.text), limit: limit, label: title)
                    .heroSelectableContainer(reader.selected(id)) { reader.select(id) }
            }
        }
    }
}

// MARK: - Memory

/// Memory: the composition bar with values in its legend, the pressure trend with its level, and swap.
struct MemoryPageHero: View {
    var model: TelemetryModel

    private struct Part: Identifiable {
        var label: String
        var id: MetricID
        var color: Color?
    }

    private static let parts: [Part] = [
        Part(label: "App", id: "memory.app", color: .accentColor), Part(label: "Wired", id: "memory.wired", color: .indigo),
        Part(label: "Compressed", id: "memory.compressed", color: .teal), Part(label: "Cached", id: "memory.cached", color: .gray),
        Part(label: "Free", id: "memory.free", color: nil),
    ]

    var body: some View {
        let r = HeroReader(model: model)
        VStack(alignment: .leading, spacing: 8) {
            composition(r)
            HStack(alignment: .top, spacing: 8) {
                pressure(r)
                swap(r)
            }
        }
    }

    @ViewBuilder private func composition(_ r: HeroReader) -> some View {
        let present = Self.parts.filter { r.number($0.id) != nil }
        let total = r.number("memory.total")
        if !present.isEmpty || total != nil {
            HeroPanel("Where memory goes", trailing: {
                MetricReadout(reader: r, id: "memory.total", label: "Total")
            }, content: {
                if !present.isEmpty {
                    let shares = CompositionGeometry.fractions(present.map { r.number($0.id) ?? 0 }, total: total)
                    CompositionBar(shares: shares, colors: present.map(\.color))
                        .frame(height: 14)
                    FlowRow(spacing: 12, lineSpacing: 2) {
                        ForEach(present) { part in
                            HStack(spacing: 4) {
                                Circle().fill(part.color ?? InstrumentInk.track).frame(width: 8, height: 8)
                                    .accessibilityHidden(true)
                                Text(part.label).font(.caption).foregroundStyle(.secondary)
                                Text(r.formatted(part.id) ?? "--").font(.caption).monospacedDigit()
                            }
                            .lineLimit(1)
                            .heroSelectable(r.selected(part.id), spoken: r.spoken(part.id, label: part.label)) { r.select(part.id) }
                        }
                    }
                }
            })
        }
    }

    @ViewBuilder private func pressure(_ r: HeroReader) -> some View {
        let level = PressureLevel.resolve(r.value("memory.pressureLevel"))
        if r.hasAny(["memory.pressure", "memory.pressureLevel"]) {
            HeroPanel("Memory pressure", trailing: {
                if let level {
                    StatusBadge(level.word, state: level.state)
                        .heroSelectable(r.selected("memory.pressureLevel"), spoken: "Memory pressure level, \(level.word), \(level.state.rawValue)",
                                        cornerRadius: 8) { r.select("memory.pressureLevel") }
                }
            }, content: {
                if let m = r.metric("memory.pressure"), m.reading != nil {
                    MetricReadout(reader: r, id: "memory.pressure", label: "Pressure", emphasis: true)
                    let marks = ScaleGeometry.thresholds(m.descriptor).filter { $0.state != .normal && (0...100).contains($0.value) }
                    if m.samples.count > 1 {
                        Sparkline(samples: m.samples, absoluteRange: 0...100, label: "Memory pressure trend", fractionDigits: 0)
                            .frame(height: TileHeight.trend)
                            .overlay { ThresholdLines(marks: marks, range: 0...100) }
                    }
                    if !marks.isEmpty {
                        FlowRow(spacing: 12, lineSpacing: 2) {
                            ForEach(marks, id: \.value) { mark in
                                HStack(spacing: 4) {
                                    Image(systemName: mark.state.symbolName).foregroundStyle(mark.state.color)
                                    Text("\(mark.state.title) from \(TelemetryFormat.value(mark.value, unit: .percent))")
                                }
                                .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            })
        }
    }

    @ViewBuilder private func swap(_ r: HeroReader) -> some View {
        if r.hasAny(["memory.swapUsed", "memory.swapTotal"]) {
            let used = r.number("memory.swapUsed")
            let total = r.number("memory.swapTotal")
            HeroPanel("Swap") {
                if let used {
                    ScaleBar(value: used, range: 0...max(total ?? used, 1), showsLabels: true, unit: .bytes, label: "Swap used")
                }
                HStack(alignment: .top, spacing: 16) {
                    MetricReadout(reader: r, id: "memory.swapUsed", label: "Used")
                    MetricReadout(reader: r, id: "memory.swapTotal", label: "Total")
                }
            }
            .frame(maxWidth: 280)
        }
    }
}

/// The 14 pt composition bar: parts in series colours on the track, the free part as the bed.
struct CompositionBar: View {
    var shares: [Double]
    var colors: [Color?]

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(roundedRect: rect, cornerRadius: size.height / 2), with: .color(InstrumentInk.track))
            context.clip(to: Path(roundedRect: rect, cornerRadius: size.height / 2))
            var x: CGFloat = 0
            for (share, color) in zip(shares, colors) where share > 0 {
                let w = size.width * CGFloat(share)
                if let color { context.fill(Path(CGRect(x: x, y: 0, width: w, height: size.height)), with: .color(color)) }
                x += w
            }
        }
        .accessibilityHidden(true)
    }
}

/// Dashed state-coloured lines over a `Sparkline` on an absolute scale. The mapping repeats the
/// Sparkline's own plot box (2 pt inset at top and bottom).
struct ThresholdLines: View {
    var marks: [ScaleThreshold]
    var range: ClosedRange<Double>

    var body: some View {
        Canvas { context, size in
            for mark in marks {
                let y = SparklineGeometry.y(mark.value, domain: range, height: size.height - 4) + 2
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(mark.state.color), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Storage

/// Storage: the capacity scale and its three figures, then read and write with latency and totals.
struct StoragePageHero: View {
    var model: TelemetryModel

    var body: some View {
        let r = HeroReader(model: model)
        VStack(alignment: .leading, spacing: 8) {
            capacity(r)
            activity(r)
        }
    }

    @ViewBuilder private func capacity(_ r: HeroReader) -> some View {
        let total = r.number("storage.total")
        let available = r.number("storage.available")
        let important = r.number("storage.availableImportant")
        if total != nil || available != nil || important != nil {
            HeroPanel("Capacity") {
                if let total, let available, total > 0 {
                    let used = min(max(total - available, 0), total)
                    let share = used / total
                    let state: MetricState = share >= 0.95 ? .warning : share >= 0.9 ? .caution : .normal
                    let marker = important.map { ScaleMarker(fraction: min(max((total - $0) / total, 0), 1), edge: .below) }
                    ScaleBar(value: used, range: 0...total,
                             thresholds: [.init(total * 0.9, .caution), .init(total * 0.95, .warning)],
                             state: state, markers: marker.map { [$0] } ?? [], showsLabels: true, unit: .bytes,
                             label: "Storage used")
                    HStack(spacing: 4) {
                        if state != .normal {
                            Image(systemName: state.symbolName).foregroundStyle(state.color)
                        }
                        Text("\(TelemetryFormat.value(used, unit: .bytes)) used, \(Int((share * 100).rounded()))%")
                            .font(.caption).monospacedDigit().foregroundStyle(state == .normal ? Color.secondary : state.color)
                    }
                    .accessibilityElement(children: .combine)
                }
                HStack(alignment: .top, spacing: 18) {
                    MetricReadout(reader: r, id: "storage.total", label: "Capacity")
                    MetricReadout(reader: r, id: "storage.available", label: "Available")
                    MetricReadout(reader: r, id: "storage.availableImportant", label: "Available with purgeable")
                    Spacer(minLength: 0)
                }
            }
        }
    }

    @ViewBuilder private func activity(_ r: HeroReader) -> some View {
        if r.hasAny(["storage.read", "storage.write", "storage.latency", "storage.totalRead", "storage.totalWritten"]) {
            HeroPanel("Read and write") {
                MirrorTrend(first: r.samples("storage.read"), second: r.samples("storage.write"),
                            unit: r.metric("storage.read")?.descriptor.unit ?? r.metric("storage.write")?.descriptor.unit ?? .bytesPerSecond,
                            firstName: "Read", secondName: "Write",
                            firstReadout: r.mirrorReadout("storage.read", label: "Read", symbol: "arrow.down.doc"),
                            secondReadout: r.mirrorReadout("storage.write", label: "Write", symbol: "arrow.up.doc"),
                            totals: [r.mirrorReadout("storage.totalRead", label: "Read since boot"),
                                     r.mirrorReadout("storage.totalWritten", label: "Written since boot")].compactMap { $0 },
                            extra: r.mirrorReadout("storage.latency", label: "Latency"),
                            minimumCeiling: 1000, selected: r.model.selection, onSelect: { r.select($0) })
            }
        }
    }
}

// MARK: - Network

/// Network: throughput with totals, the Wi-Fi signal card, then the network quality test.
struct NetworkPageHero: View {
    var model: TelemetryModel

    private static let wifiIDs: [MetricID] = ["wifi.rssi", "wifi.noise", "wifi.snr", "wifi.phyMode", "wifi.band",
                                              "wifi.channel", "wifi.width", "wifi.txRate", "wifi.security"]

    var body: some View {
        let r = HeroReader(model: model)
        VStack(alignment: .leading, spacing: 8) {
            if r.hasAny(["network.down", "network.up", "network.totalDown", "network.totalUp"]) {
                HeroPanel("Throughput") {
                    MirrorTrend(first: r.samples("network.down"), second: r.samples("network.up"),
                                unit: r.metric("network.down")?.descriptor.unit ?? r.metric("network.up")?.descriptor.unit ?? .bytesPerSecond,
                                firstReadout: r.mirrorReadout("network.down", label: "Download", symbol: "arrow.down"),
                                secondReadout: r.mirrorReadout("network.up", label: "Upload", symbol: "arrow.up"),
                                totals: [r.mirrorReadout("network.totalDown", label: "Downloaded"),
                                         r.mirrorReadout("network.totalUp", label: "Uploaded")].compactMap { $0 },
                                minimumCeiling: 1000, selected: model.selection, onSelect: { r.select($0) })
                }
            }
            if r.hasAny(Self.wifiIDs) {
                HeroPanel("Wi-Fi signal") { signal(r) }
            }
            NetworkTestCard(model: model.network)
        }
    }

    private func signal(_ r: HeroReader) -> some View {
        let channelValue = r.value("wifi.channel")
        let channel = ChannelStrip.channel(channelValue)
        let band = ChannelStrip.Band.parse(r.value("wifi.band"))
        var facts: [SignalCard.Fact] = []
        for (id, label) in [("wifi.phyMode", "Wi-Fi standard"), ("wifi.band", "Band"), ("wifi.channel", "Channel"),
                            ("wifi.width", "Channel width"), ("wifi.txRate", "Transmit rate"), ("wifi.security", "Security")] as [(MetricID, String)] {
            guard var text = r.formatted(id) else { continue }
            if id == "wifi.channel", let channel { text = "ch \(channel)" }
            facts.append(.init(id: id, text: text, spoken: r.spoken(id, label: label)))
        }
        return SignalCard(rssi: r.number("wifi.rssi"), noise: r.number("wifi.noise"), snr: r.number("wifi.snr"),
                          rssiSamples: r.samples("wifi.rssi"), noiseSamples: r.samples("wifi.noise"), facts: facts,
                          channel: channel, band: band, widthMHz: ChannelStrip.widthMHz(r.value("wifi.width")),
                          selected: model.selection, onSelect: { r.select($0) })
    }
}

// MARK: - Display

/// Display: the luminance scale with ambient light, EDR and chips, then the display info card.
struct DisplayPageHero: View {
    var model: TelemetryModel

    private static let ids: [MetricID] = ["display.nits", "display.nitsCap", "display.brightness", "display.ambientLux",
                                          "display.edrHeadroom", "display.edrPotential", "display.autoBrightness",
                                          "display.trueTone", "display.nightShift"]

    var body: some View {
        let r = HeroReader(model: model)
        VStack(alignment: .leading, spacing: 8) {
            if r.hasAny(Self.ids) {
                HeroPanel("Luminance") {
                    LuminanceScale(
                        nits: r.number("display.nits"), nitsCap: r.number("display.nitsCap"),
                        brightnessPercent: r.metric("display.brightness").flatMap { m in
                            m.reading?.value.number.map { HeroFormat.percent($0, m.descriptor) }
                        },
                        estimated: r.metric("display.nits")?.reading?.quality == .estimated,
                        ambientLux: r.number("display.ambientLux"),
                        edrHeadroom: r.number("display.edrHeadroom"), edrPotential: r.number("display.edrPotential"),
                        chips: [("display.autoBrightness", "Auto-brightness"), ("display.trueTone", "True Tone"),
                                ("display.nightShift", "Night Shift")].compactMap { id, label in
                            r.flag(MetricID(id)).map { LuminanceScale.Chip(id: MetricID(id), label: label, on: $0) }
                        },
                        selected: model.selection, onSelect: { r.select($0) })
                }
            }
            DisplayInfoCard(model: model)
        }
    }
}

// MARK: - Input and lid

/// Input and lid: the lid in profile beside the keyboard backlight.
struct InputPageHero: View {
    var model: TelemetryModel

    var body: some View {
        let r = HeroReader(model: model)
        if r.hasAny(["lid.angle", "lid.closed", "keyboard.backlight", "keyboard.backlightAuto"]) {
            HeroPanel("Lid and keyboard") {
                HStack(alignment: .top, spacing: 20) {
                    if r.hasAny(["lid.angle", "lid.closed"]) {
                        LidView(angle: r.number("lid.angle"), closed: r.flag("lid.closed"),
                                selected: model.selection, onSelect: { r.select($0) })
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        ScaleReadout(reader: r, id: "keyboard.backlight", label: "Keyboard backlight")
                        FlagChip(reader: r, id: "keyboard.backlightAuto", on: "Auto-brightness on", off: "Auto-brightness off")
                    }
                    .frame(maxWidth: 360, alignment: .leading)
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

// MARK: - System

/// System: the spec card launcher, the uptime bar and the sleep and wake log.
struct SystemPageHero: View {
    var model: TelemetryModel

    var body: some View {
        let r = HeroReader(model: model)
        VStack(alignment: .leading, spacing: 8) {
            SpecCardLauncher(model: model)
            if r.hasAny(["system.uptime", "system.awakeTime"]) {
                HeroPanel("Uptime") { uptime(r) }
            }
            EventListPanel(reader: r, id: "system.sleepLog", title: "Sleep and wake")
        }
    }

    @ViewBuilder private func uptime(_ r: HeroReader) -> some View {
        let up = r.number("system.uptime")
        let awake = r.number("system.awakeTime")
        if let up, up > 0 {
            let share = UptimeGeometry.awakeFraction(uptime: up, awake: awake)
            UptimeBar(awakeShare: share)
                .frame(height: 14)
            HStack {
                let boot = (r.metric("system.uptime")?.reading?.date ?? Date()).addingTimeInterval(-up)
                Text("Booted \(boot.formatted(.dateTime.month(.abbreviated).day().hour().minute()))")
                Spacer()
                Text("Now")
            }
            .font(.caption2).foregroundStyle(.tertiary)
            .accessibilityHidden(true)
        }
        HStack(alignment: .top, spacing: 18) {
            if let up {
                let value = HeroFormat.span(up)
                readout(r, "system.uptime", label: "Up", value: value, spoken: "Time since boot, \(value)")
            }
            if let awake {
                let share = UptimeGeometry.awakeFraction(uptime: up, awake: awake)
                let value = HeroFormat.span(awake) + (share.map { " (\(Int(($0 * 100).rounded()))%)" } ?? "")
                readout(r, "system.awakeTime", label: "Awake", value: value, spoken: "Time awake, \(value)")
            }
            Spacer(minLength: 0)
        }
    }

    private func readout(_ r: HeroReader, _ id: MetricID, label: String, value: String, spoken: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.weight(.semibold)).monospacedDigit().lineLimit(1)
        }
        .heroSelectable(r.selected(id), spoken: spoken) { r.select(id) }
    }
}

/// The 14 pt uptime bar: boot at the left edge, now at the right, the awake share filled and the
/// rest (asleep) as the track. Without an awake figure the whole span is filled.
struct UptimeBar: View {
    var awakeShare: Double?

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(roundedRect: rect, cornerRadius: size.height / 2), with: .color(InstrumentInk.track))
            let share = awakeShare ?? 1
            guard share > 0 else { return }
            let w = max(size.width * CGFloat(share), size.height)
            context.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: size.height), cornerRadius: size.height / 2),
                         with: .color(.accentColor))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Security

/// Security: a checklist, one 28 pt row per posture leaf with a status badge and the command it
/// comes from.
struct SecurityPageHero: View {
    var model: TelemetryModel

    var body: some View {
        let r = HeroReader(model: model)
        let rows: [Row] = TelemetryLayout.securityChecklist.compactMap { id in
            guard let m = r.metric(id), m.reading != nil else { return nil }
            return Row(id: id, metric: m)
        }
        if !rows.isEmpty {
            HeroPanel("Security posture") {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        self.row(r, row.id, row.metric)
                    }
                }
            }
        }
    }

    private struct Row: Identifiable {
        var id: MetricID
        var metric: MetricModel
    }

    private func row(_ r: HeroReader, _ id: MetricID, _ m: MetricModel) -> some View {
        let value = m.reading?.value
        let verdict = SecurityPosture.verdict(id: id, value: value)
        let word = SecurityPosture.word(value, descriptor: m.descriptor)
        let source = m.descriptor.source.detail
        let stateWord = SecurityPosture.state(verdict).map { $0 == .normal ? "good" : $0.rawValue } ?? "no verdict"
        return HStack(spacing: 10) {
            Text(m.descriptor.title).font(.body).lineLimit(1)
            Spacer(minLength: 8)
            Text(source).font(.caption.monospaced()).foregroundStyle(.tertiary)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 260, alignment: .trailing)
            PostureBadge(word: word, verdict: verdict).frame(minWidth: 120, alignment: .leading)
        }
        .frame(height: 28)
        .heroSelectable(r.selected(id), spoken: "\(m.descriptor.title), \(word), \(stateWord). Source: \(source)",
                        inset: EdgeInsets(top: 0, leading: 3, bottom: 0, trailing: 3)) { r.select(id) }
    }
}

/// A posture value: a `StatusBadge` for a verdict, a neutral mark for an unknown one.
struct PostureBadge: View {
    var word: String
    var verdict: SecurityPosture.Verdict

    var body: some View {
        if let state = SecurityPosture.state(verdict) {
            StatusBadge(word, state: state)
        } else {
            HStack(spacing: 4) {
                Image(systemName: "circle.dashed").foregroundStyle(.secondary).accessibilityHidden(true)
                Text(word).foregroundStyle(.secondary).lineLimit(1)
            }
            .font(.caption)
        }
    }
}

// MARK: - Peripherals

/// Peripherals: the Bluetooth connection events (device cards are a separate piece).
struct PeripheralsPageHero: View {
    var model: TelemetryModel

    var body: some View {
        EventListPanel(reader: HeroReader(model: model), id: "bluetooth.connectEvents", title: "Bluetooth connections")
    }
}

// MARK: - Audio and capture

/// Audio and capture: the output and input cards and the clients using them.
struct AudioPageHero: View {
    var model: TelemetryModel

    var body: some View {
        let r = HeroReader(model: model)
        VStack(alignment: .leading, spacing: 8) {
            if r.hasAny(["audio.output.volume", "audio.output.volumeDB", "audio.output.muted"]) {
                HeroPanel("Output") {
                    ScaleReadout(reader: r, id: "audio.output.volume", label: "Volume")
                    HStack(alignment: .top, spacing: 18) {
                        MetricReadout(reader: r, id: "audio.output.volumeDB", label: "Level")
                        FlagChip(reader: r, id: "audio.output.muted", on: "Muted", off: "Not muted",
                                 symbols: ("speaker.slash.fill", "speaker.wave.2.fill"))
                        Spacer(minLength: 0)
                    }
                }
            }
            if r.hasAny(["audio.input.gain", "audio.input.gainDB", "audio.input.muted"]) {
                HeroPanel("Input") {
                    ScaleReadout(reader: r, id: "audio.input.gain", label: "Gain")
                    HStack(alignment: .top, spacing: 18) {
                        MetricReadout(reader: r, id: "audio.input.gainDB", label: "Level")
                        FlagChip(reader: r, id: "audio.input.muted", on: "Muted", off: "Not muted",
                                 symbols: ("mic.slash.fill", "mic.fill"))
                        Spacer(minLength: 0)
                    }
                }
            }
            EventListPanel(reader: r, id: "audio.clients", title: "Apps using audio")
        }
    }
}
