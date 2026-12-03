import QalmCore
import SwiftUI

/// Pure helpers for `LuminanceScale` (spec 4.12).
enum LuminanceGeometry {
    /// The scale's range: 0…cap when the cap is known, otherwise 0…the next 100 nits above the
    /// reading, never below 500.
    static func range(nits: Double?, cap: Double?) -> ClosedRange<Double> {
        if let cap, cap.isFinite, cap > 0 { return 0...cap }
        let reading = (nits?.isFinite ?? false) ? max(nits!, 0) : 0
        return 0...max((reading / 100).rounded(.up) * 100, 500)
    }

    /// The brightness slider as a marker under the nits track: its 0–100% position across the
    /// same width, so the slider-to-nits curve shows. Nil for a missing or non-finite value.
    static func brightnessMarker(percent: Double?) -> ScaleMarker? {
        guard let percent, percent.isFinite else { return nil }
        return ScaleMarker(fraction: min(max(percent / 100, 0), 1), edge: .below)
    }

    /// "EDR 1.0× of 2.0×" (either part may be missing); nil with neither.
    static func edrText(headroom: Double?, potential: Double?) -> String? {
        func f(_ v: Double) -> String { String(format: "%.1f×", v) }
        switch (headroom?.isFinite == true ? headroom : nil, potential?.isFinite == true ? potential : nil) {
        case let (h?, p?): return "EDR \(f(h)) of \(f(p))"
        case let (h?, nil): return "EDR \(f(h))"
        case let (nil, p?): return "EDR up to \(f(p))"
        default: return nil
        }
    }
}

/// The log-scaled 5-step ambient light level (spec 4.12): a step lights per decade, at 1, 10,
/// 100, 1 k and 10 k lux.
enum LuxLevel {
    static let steps: [Double] = [1, 10, 100, 1_000, 10_000]

    /// How many of the five steps are lit: 0 below 1 lux (or without a finite value), 5 from 10 k lux.
    static func filled(_ lux: Double?) -> Int {
        guard let lux, lux.isFinite else { return 0 }
        return steps.filter { lux >= $0 }.count
    }

    /// A plain word for the level, spoken and shown with the cells.
    static func word(_ lux: Double?) -> String {
        switch filled(lux) {
        case 0: "Dark"
        case 1: "Dim"
        case 2: "Indoor"
        case 3: "Bright indoor"
        case 4: "Daylight"
        default: "Direct sun"
        }
    }
}

/// The Display hero (spec 4.12): a `ScaleBar` 0…`nitsCap` with graduations every 100 nits, the
/// hero value ("180 nits"), a pointer below the track for the brightness slider, and on the right
/// ambient light with a five-step log level, the EDR line and chips for auto-brightness, True
/// Tone and Night Shift. The "Estimated" tag shows when the nits reading is an estimate.
///
/// Each value is a selectable part: `onSelect` gets the metric, `selected` wears the accent ring.
struct LuminanceScale: View {
    struct Chip: Identifiable, Equatable {
        var id: MetricID
        var label: String
        var on: Bool

        var text: String { "\(label) \(on ? "on" : "off")" }
    }

    var nits: Double?
    var nitsCap: Double?
    /// The brightness slider, 0–100.
    var brightnessPercent: Double?
    var estimated: Bool = false
    var ambientLux: Double?
    var edrHeadroom: Double?
    var edrPotential: Double?
    var chips: [Chip] = []
    var selected: MetricID?
    var onSelect: (MetricID) -> Void = { _ in }

    static let sideWidth: CGFloat = 150

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            scale
            if hasSide {
                side.frame(width: Self.sideWidth, alignment: .leading)
            }
        }
    }

    private var hasSide: Bool {
        ambientLux != nil || LuminanceGeometry.edrText(headroom: edrHeadroom, potential: edrPotential) != nil || !chips.isEmpty
    }

    // MARK: Scale

    private var scale: some View {
        let range = LuminanceGeometry.range(nits: nits, cap: nitsCap)
        return VStack(alignment: .leading, spacing: 6) {
            if nits != nil || nitsCap != nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let nits {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(String(Int(nits.rounded())))
                                .font(.largeTitle.weight(.semibold)).monospacedDigit().lineLimit(1)
                            Text("nits").font(.body).foregroundStyle(.secondary)
                        }
                        .heroSelectable(selected == "display.nits",
                                        spoken: "Luminance, \(Int(nits.rounded())) nits\(estimated ? ", estimated" : "")") {
                            onSelect("display.nits")
                        }
                        if estimated { TagLabel("Estimated", tint: .muted) }
                    }
                    Spacer(minLength: 0)
                    if let nitsCap {
                        Text("Peak \(Int(nitsCap.rounded())) nits").font(.caption).foregroundStyle(.secondary)
                            .heroSelectable(selected == "display.nitsCap", spoken: "Peak luminance, \(Int(nitsCap.rounded())) nits") {
                                onSelect("display.nitsCap")
                            }
                    }
                }
            }
            if nits != nil {
                ScaleBar(value: nits, range: range, markers: LuminanceGeometry.brightnessMarker(percent: brightnessPercent).map { [$0] } ?? [],
                         tickStep: 100, showsLabels: true, unit: .nits, label: "Luminance")
            }
            if let b = brightnessPercent, b.isFinite {
                HStack(spacing: 4) {
                    Image(systemName: "arrowtriangle.up.fill").font(.caption2).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text("Brightness slider \(Int(b.rounded()))%").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                .heroSelectable(selected == "display.brightness", spoken: "Brightness slider, \(Int(b.rounded())) percent") {
                    onSelect("display.brightness")
                }
            }
        }
    }

    // MARK: Side column

    private var side: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let lux = ambientLux, lux.isFinite {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "sun.max").font(.subheadline).foregroundStyle(.secondary).accessibilityHidden(true)
                        Text("\(TelemetryFormat.value(lux, unit: .none, fractionDigits: 0)) lx")
                            .font(.body.weight(.semibold)).monospacedDigit().lineLimit(1)
                    }
                    luxCells(LuxLevel.filled(lux))
                        .frame(height: 6)
                    Text(LuxLevel.word(lux)).font(.caption).foregroundStyle(.secondary)
                }
                .heroSelectable(selected == "display.ambientLux",
                                spoken: "Ambient light, \(Int(lux.rounded())) lux, \(LuxLevel.word(lux))") {
                    onSelect("display.ambientLux")
                }
            }
            if let h = edrHeadroom, h.isFinite {
                edrParts(headroom: h)
            } else if let p = edrPotential, p.isFinite {
                edrParts(headroom: nil, potential: p)
            }
            if !chips.isEmpty {
                FlowRow(spacing: 6, lineSpacing: 4) {
                    ForEach(chips) { chip in
                        TagLabel(chip.text, tint: chip.on ? .accent : .muted)
                            .heroSelectable(selected == chip.id, spoken: chip.text, cornerRadius: 8) { onSelect(chip.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func edrParts(headroom: Double?, potential: Double? = nil) -> some View {
        let pot = headroom != nil ? edrPotential.flatMap { $0.isFinite ? $0 : nil } : potential
        HStack(spacing: 4) {
            Text("EDR").font(.caption).foregroundStyle(.secondary)
            if let headroom {
                Text(String(format: "%.1f×", headroom)).font(.caption).monospacedDigit()
                    .heroSelectable(selected == "display.edrHeadroom", spoken: "EDR headroom, \(String(format: "%.1f", headroom)) times") {
                        onSelect("display.edrHeadroom")
                    }
            }
            if let pot {
                if headroom != nil { Text("of").font(.caption).foregroundStyle(.secondary) }
                Text(String(format: "%.1f×", pot)).font(.caption).monospacedDigit()
                    .heroSelectable(selected == "display.edrPotential", spoken: "EDR potential, \(String(format: "%.1f", pot)) times") {
                        onSelect("display.edrPotential")
                    }
            }
        }
        .lineLimit(1)
    }

    private func luxCells(_ filled: Int) -> some View {
        Canvas { context, size in
            let n = LuxLevel.steps.count
            let gap: CGFloat = 2
            let cell = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
            for i in 0..<n {
                let rect = CGRect(x: CGFloat(i) * (cell + gap), y: 0, width: cell, height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(i < filled ? Color.accentColor : InstrumentInk.track))
            }
        }
        .accessibilityHidden(true)
    }
}
