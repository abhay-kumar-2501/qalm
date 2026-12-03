import QalmCore
import SwiftUI

/// Pure geometry and parsing for the channel strip of `SignalCard` (spec 4.11).
enum ChannelStrip {
    enum Band: Equatable, Sendable {
        case ghz24, ghz5, ghz6

        var title: String {
            switch self {
            case .ghz24: "2.4 GHz"
            case .ghz5: "5 GHz"
            case .ghz6: "6 GHz"
            }
        }

        /// The channel numbers the strip spans, as printed at its ends.
        var channels: ClosedRange<Int> {
            switch self {
            case .ghz24: 1...14
            case .ghz5: 36...165
            case .ghz6: 1...233
            }
        }

        /// The frequency span of the strip in MHz: from the lower edge of the first channel to the
        /// upper edge of the last (a 20 MHz channel is centre ± 10; 2.4 GHz channels are 22 MHz wide).
        var spanMHz: ClosedRange<Double> {
            switch self {
            case .ghz24: 2401...2495
            case .ghz5: 5170...5835
            case .ghz6: 5945...7125
            }
        }

        /// A band from a number: 2.4, 5 or 6 (GHz), or a frequency in MHz.
        static func from(number n: Double) -> Band? {
            guard n.isFinite, n > 0 else { return nil }
            if n >= 1000 { return n < 3000 ? .ghz24 : n < 5925 ? .ghz5 : n <= 7125 ? .ghz6 : nil }
            if abs(n - 2.4) < 0.05 { return .ghz24 }
            if n == 5 { return .ghz5 }
            if n == 6 { return .ghz6 }
            return nil
        }

        /// A band from reading text: "5 GHz", "2.4GHz", "6 GHz", "5".
        static func parse(_ text: String) -> Band? {
            firstNumber(in: text).flatMap { from(number: $0) }
        }

        /// A band from a reading value (number or text).
        static func parse(_ value: MetricValue?) -> Band? {
            switch value {
            case .number(let n)?: from(number: n)
            case .text(let s)?: parse(s)
            default: nil
            }
        }

        /// The band a channel number can only belong to: 1–14 is 2.4 GHz, above that 5 GHz (6 GHz
        /// shares 1–233 with both, so it is never inferred).
        static func infer(channel: Int) -> Band? {
            switch channel {
            case 1...14: .ghz24
            case 15...177: .ghz5
            default: nil
            }
        }
    }

    /// The first decimal number in a text ("80 MHz" is 80, "ch 36" is 36), or nil.
    static func firstNumber(in text: String) -> Double? {
        var digits = ""
        var seenDot = false
        for ch in text {
            if ch.isNumber, ch.isASCII { digits.append(ch) }
            else if ch == ".", !digits.isEmpty, !seenDot { digits.append(ch); seenDot = true }
            else if !digits.isEmpty { break }
        }
        while digits.hasSuffix(".") { digits.removeLast() }
        return Double(digits)
    }

    /// A channel number from a reading value (number or text such as "ch 36" or "36 (5 GHz)").
    static func channel(_ value: MetricValue?) -> Int? {
        switch value {
        case .number(let n)?: n.isFinite && n >= 1 && n <= 233 ? Int(n.rounded()) : nil
        case .text(let s)?: firstNumber(in: s).flatMap { $0 >= 1 && $0 <= 233 ? Int($0) : nil }
        default: nil
        }
    }

    /// A channel width in MHz from a reading value ("80 MHz", 80).
    static func widthMHz(_ value: MetricValue?) -> Double? {
        switch value {
        case .number(let n)?: n.isFinite && n > 0 ? n : nil
        case .text(let s)?: firstNumber(in: s).flatMap { $0 > 0 ? $0 : nil }
        default: nil
        }
    }

    /// The centre frequency of a channel in MHz, or nil when the channel does not exist in the band.
    static func centerMHz(channel: Int, band: Band) -> Double? {
        guard band.channels.contains(channel) else { return nil }
        switch band {
        case .ghz24: return channel == 14 ? 2484 : 2407 + 5 * Double(channel)
        case .ghz5: return 5000 + 5 * Double(channel)
        case .ghz6: return 5950 + 5 * Double(channel)
        }
    }

    /// The occupied span as fractions `(start, end)` of the strip: the channel centre ± width / 2
    /// (20 MHz without a width), clamped to the strip. Nil when the channel is not in the band.
    static func occupied(channel: Int, widthMHz: Double?, band: Band) -> (start: Double, end: Double)? {
        guard let center = centerMHz(channel: channel, band: band) else { return nil }
        let width = (widthMHz?.isFinite ?? false) && widthMHz! > 0 ? widthMHz! : 20
        let span = band.spanMHz
        let total = span.upperBound - span.lowerBound
        let lo = (center - width / 2 - span.lowerBound) / total
        let hi = (center + width / 2 - span.lowerBound) / total
        return (min(max(lo, 0), 1), min(max(hi, 0), 1))
    }
}

/// The Wi-Fi link card (spec 4.11): RSSI on a −90…−30 dBm `ScaleBar` with fixed marks at −70
/// (caution) and −80 (warning) and the noise floor drawn from the left edge, the SNR annotated
/// between them, a trend of RSSI with the noise as the dashed second series, a facts row and the
/// channel strip. The SSID, BSSID and country are not here (they stay masked tiles).
///
/// Each value is a selectable part: `onSelect` gets the metric, `selected` wears the accent ring.
struct SignalCard: View {
    struct Fact: Identifiable, Equatable {
        var id: MetricID
        var text: String
        var spoken: String
    }

    static let rssiRange: ClosedRange<Double> = -90 ... -30
    static let rssiThresholds: [ScaleThreshold] = [.init(-80, .warning), .init(-70, .caution)]

    var rssi: Double?
    var noise: Double?
    var snr: Double?
    var rssiSamples: [MetricSample] = []
    var noiseSamples: [MetricSample] = []
    /// phy mode, band, channel, width, tx rate, security, in that order; absent ones are left out.
    var facts: [Fact] = []
    var channel: Int?
    var band: ChannelStrip.Band?
    var widthMHz: Double?
    var window: TimeInterval = 600
    var cursor: Date? = nil
    var now: Date? = nil
    var selected: MetricID?
    var onSelect: (MetricID) -> Void = { _ in }

    /// The state of an RSSI value against the fixed marks.
    static func state(rssi: Double) -> MetricState {
        ScaleGeometry.state(rssi, thresholds: rssiThresholds, below: true)
    }

    /// "SNR 37 dB": the reading's own value, else RSSI − noise, else nil.
    static func snrText(snr: Double?, rssi: Double?, noise: Double?) -> String? {
        let value = snr ?? (rssi != nil && noise != nil ? rssi! - noise! : nil)
        guard let value, value.isFinite else { return nil }
        return "SNR \(Int(value.rounded())) dB"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let rssi {
                ScaleBar(value: rssi, range: Self.rssiRange, thresholds: Self.rssiThresholds,
                         state: Self.state(rssi: rssi), showsLabels: true, unit: .dBm, label: "Signal strength",
                         floorValue: noise)
            }
            if rssiSamples.count > 1 {
                Sparkline(samples: rssiSamples, second: noiseSamples.count > 1 ? noiseSamples : nil, window: window,
                          cursor: cursor, now: now, label: "Signal and noise trend", fractionDigits: 0)
                    .frame(height: 64)
            }
            if !facts.isEmpty {
                FlowRow(spacing: 10, lineSpacing: 2) {
                    ForEach(facts) { fact in
                        Text(fact.text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            .heroSelectable(selected == fact.id, spoken: fact.spoken) { onSelect(fact.id) }
                    }
                }
            }
            if let channel, let band = band ?? ChannelStrip.Band.infer(channel: channel),
               let span = ChannelStrip.occupied(channel: channel, widthMHz: widthMHz, band: band) {
                channelStrip(channel: channel, band: band, span: span)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            if let rssi {
                let state = Self.state(rssi: rssi)
                part("wifi.rssi", label: "Signal", value: TelemetryFormat.value(rssi, unit: .dBm, fractionDigits: 0),
                     spoken: "Signal strength, \(Int(rssi.rounded())) decibel milliwatts, \(state.rawValue)",
                     state: state, emphasis: true)
            }
            if let noise {
                part("wifi.noise", label: "Noise", value: TelemetryFormat.value(noise, unit: .dBm, fractionDigits: 0),
                     spoken: "Noise floor, \(Int(noise.rounded())) decibel milliwatts")
            }
            if let text = Self.snrText(snr: snr, rssi: rssi, noise: noise) {
                let value = snr ?? (rssi! - noise!)
                part("wifi.snr", label: "Signal to noise", value: text.replacingOccurrences(of: "SNR ", with: ""),
                     spoken: "Signal to noise ratio, \(Int(value.rounded())) decibels")
            }
            Spacer(minLength: 0)
        }
    }

    private func part(_ id: MetricID, label: String, value: String, spoken: String, state: MetricState = .normal,
                      emphasis: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 4) {
                if state != .normal {
                    Image(systemName: state.symbolName).font(.subheadline).foregroundStyle(state.color)
                }
                Text(value)
                    .font(emphasis ? .title2.weight(.semibold) : .body.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(state == .normal ? Color.primary : state.color)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .heroSelectable(selected == id, spoken: spoken) { onSelect(id) }
    }

    // MARK: Channel strip

    private func channelStrip(channel: Int, band: ChannelStrip.Band, span: (start: Double, end: Double)) -> some View {
        VStack(spacing: 2) {
            Canvas { context, size in
                let track = CGRect(x: 0, y: 0, width: size.width, height: size.height)
                context.fill(Path(roundedRect: track, cornerRadius: size.height / 2), with: .color(InstrumentInk.track))
                let x0 = size.width * CGFloat(span.start), x1 = size.width * CGFloat(span.end)
                let rect = CGRect(x: x0, y: 0, width: max(x1 - x0, 3), height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: size.height / 2), with: .color(.accentColor))
            }
            .frame(height: 12)
            HStack {
                Text("\(band.channels.lowerBound)")
                Spacer()
                Text(band.title)
                Spacer()
                Text("\(band.channels.upperBound)")
            }
            .font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Channel strip, \(band.title)")
        .accessibilityValue("Channel \(channel)\(widthMHz.map { ", \(Int($0.rounded())) megahertz wide" } ?? "")")
    }
}
