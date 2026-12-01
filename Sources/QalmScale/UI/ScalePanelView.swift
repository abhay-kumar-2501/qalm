import AppKit
import QalmCore
import SwiftUI

/// What the panel's controller offers the view.
@MainActor struct ScalePanelActions {
    var copy: (String) -> Void
    var close: () -> Void
    var zoneCenter: (CGPoint) -> Void
}

/// A horizontal tape of grams under a fixed centre mark, drawn with system colours.
struct ScaleTape: View {
    var grams: Double
    var accent: Bool
    static let pointsPerGram: CGFloat = 4
    static let minorEvery = 2.0
    static let majorEvery = 10.0
    static let minorLength: CGFloat = 5
    static let majorLength: CGFloat = 10

    /// Tick positions (grams) visible within `halfSpan` grams of `centre`, and whether each is major.
    static func ticks(around centre: Double, halfSpan: Double) -> [(grams: Double, major: Bool)] {
        let lowest = ((centre - halfSpan) / minorEvery).rounded(.up) * minorEvery
        var out: [(Double, Bool)] = []
        var value = lowest
        while value <= centre + halfSpan {
            let rounded = (value / majorEvery).rounded() * majorEvery
            out.append((value, abs(value - rounded) < 1e-6))
            value += minorEvery
        }
        return out
    }

    var body: some View {
        Canvas { context, size in
            let mid = size.width / 2
            let half = Double(mid / Self.pointsPerGram)
            for tick in Self.ticks(around: grams, halfSpan: half) {
                let x = mid + CGFloat(tick.grams - grams) * Self.pointsPerGram
                let length = tick.major ? Self.majorLength : Self.minorLength
                var path = Path()
                path.move(to: CGPoint(x: x, y: size.height - length))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path, with: .color(.secondary), lineWidth: 1)
                if tick.major, tick.grams >= 0 {
                    let label = Text(String(Int(tick.grams))).font(.caption2)
                        .foregroundStyle(.tertiary)
                    context.draw(label, at: CGPoint(x: x, y: size.height - length - 7))
                }
            }
            var mark = Path()
            mark.move(to: CGPoint(x: mid, y: 0))
            mark.addLine(to: CGPoint(x: mid, y: size.height - Self.majorLength))
            context.stroke(mark, with: .color(accent ? Color.accentColor : Color.secondary),
                           lineWidth: 2)
        }
        .frame(height: 28)
        .clipShape(RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
        .background(.quaternary.opacity(0.6),
                    in: RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct ScalePanelView: View {
    @Bindable var session: ScaleSession
    var actions: ScalePanelActions
    @State private var overlay: Overlay?
    @State private var calibration: CalibrationModel?
    @State private var check: CheckModel?
    @State private var logName = ""
    enum Overlay: Equatable { case calibrate, check, about, log, sensor }

    static let panelSize = CGSize(width: 440, height: 380)
    static let zoneSize = CGSize(width: 200, height: 140)

    var body: some View {
        ZStack {
            NativePanel(title: "Scale", badge: badge, captions: [session.unit.rawValue],
                        footer: PanelFooter(context: footer, keyHints: keyHints)) {
                content
            }
            if let overlay {
                overlayCard(overlay)
                    .transition(.opacity)
            }
        }
        .frame(width: Self.panelSize.width, height: Self.panelSize.height)
        .background { PointerTracker { session.setPointerOutside($0) } }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in handleKey(press) }
        .onChange(of: session.reading.phase) { _, phase in calibration?.phaseChanged(phase) }
        .animation(.default, value: overlay)
    }

    // MARK: Header and footer

    private var badge: PanelBadge {
        if session.isPaused { return PanelBadge("Paused", state: .caution) }
        switch session.reading.phase {
        case .noContact: return PanelBadge("No contact", state: .caution)
        case .settling: return PanelBadge("Settling", state: .caution)
        case .tared: return PanelBadge("Tared", state: .normal)
        case .weighing: return PanelBadge("Settling", state: .caution)
        case .stable: return PanelBadge("Stable", state: .normal)
        case .overRange: return PanelBadge("Over range", state: .warning)
        }
    }

    private var footer: String {
        let rate = session.frameRate.map { String(format: " · %.0f Hz", $0) } ?? ""
        switch session.mode {
        case .contactForce: return "Source: MultitouchSupport\(rate)"
        case .pressureEvent: return "Source: NSEvent pressureChange"
        }
    }

    private var keyHints: [KeyHint] {
        [KeyHint(keys: ["T"], action: "Tare"), KeyHint(keys: ["H"], action: "Hold"),
         KeyHint(keys: ["L"], action: "Log"), KeyHint(keys: ["U"], action: "Unit"),
         KeyHint(keys: ["C"], action: "Calibrate"), KeyHint(keys: ["⎋"], action: "Close")]
    }

    // MARK: Content

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            hero
            if session.isRelative {
                ProgressView(value: min(max(session.relativeLevel, 0), 1))
                    .accessibilityLabel("Relative pressure")
                    .accessibilityValue(String(format: "%.2f", session.relativeLevel))
                    .frame(height: 28)
            } else {
                ScaleTape(grams: session.heroGrams ?? 0,
                          accent: session.reading.phase == .stable)
            }
            lamps
            readouts
            HStack(alignment: .bottom, spacing: 8) {
                logButton.frame(width: 96, alignment: .leading)
                zone
                menuOverlays.frame(width: 96, alignment: .trailing)
            }
        }
        .padding(NativeMetrics.padding)
    }

    private var hero: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if session.isPaused {
                Text("Paused. Touch to resume")
                    .font(.title3).foregroundStyle(.orange)
            } else if session.reading.phase == .overRange {
                Text("Over range").font(.largeTitle).foregroundStyle(.red)
            } else if let grams = session.heroGrams {
                let digits = ScaleDigits.format(grams: grams, unit: session.unit)
                let dim = session.reading.phase == .stable || session.held != nil
                if session.isRelative {
                    Text(String(format: "%.2f", session.relativeLevel))
                        .font(.largeTitle.monospacedDigit()).foregroundStyle(.primary)
                    Text("Rel").font(.body).foregroundStyle(.secondary)
                } else {
                    (Text(digits.lead).foregroundStyle(.primary)
                        + Text(digits.last).foregroundStyle(dim ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary)))
                        .font(.largeTitle.monospacedDigit())
                    Text(digits.unit).font(.body).foregroundStyle(.secondary)
                    trendGlyph
                    if session.held != nil { TagLabel("Hold", tint: .accent) }
                    if let pm = session.plusMinus {
                        Text(String(format: "± %.1f g", pm)).font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(prompt).font(.body).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { if session.isPaused { session.resume() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenReading)
    }

    private var prompt: String {
        if session.isPaused { return "Paused. Touch to resume" }
        if session.reading.phase == .noContact { return "Rest one fingertip lightly on a corner of the trackpad." }
        return ""
    }

    private var spokenReading: String {
        if session.isPaused { return "Paused. Touch to resume." }
        if session.reading.phase == .overRange { return "Over range." }
        guard let grams = session.heroGrams else { return prompt }
        if session.isRelative { return "Relative pressure, not a weight." }
        let digits = ScaleDigits.format(grams: grams, unit: session.unit)
        return "\(digits.text) \(session.unit == .grams ? "grams" : "ounces"), \(session.reading.isStable ? "stable" : "settling")"
    }

    @ViewBuilder private var trendGlyph: some View {
        switch session.trend {
        case .rising: Text("↑").font(.subheadline).foregroundStyle(.secondary)
        case .falling: Text("↓").font(.subheadline).foregroundStyle(.secondary)
        case .steady: EmptyView()
        }
    }

    private var lamps: some View {
        HStack(spacing: 6) {
            TagLabel("Contact", tint: session.reading.contacts > 0 ? .accent : .primary)
            TagLabel("Stable", tint: session.reading.isStable ? .normal : .primary)
            TagLabel("Tared", tint: session.reading.tare != nil ? .normal : .primary)
            TagLabel(session.needsRecheck ? "Re-check calibration" : "Calibrated",
                    tint: session.calibration == nil ? .primary : (session.needsRecheck ? .caution : .normal))
            if session.pointerOutside {
                TagLabel("▲ Pointer outside", tint: .caution)
            }
            Spacer(minLength: 0)
        }
    }

    private var readouts: some View {
        HStack(alignment: .top, spacing: 14) {
            small("Raw", String(format: "%.1f", session.reading.filtered))
            small("Tare", session.reading.tare.map { String(format: "%.1f", $0) } ?? "--")
            small("Contacts", "\(session.reading.contacts)")
            small("Gain", String(format: "%.3f", session.calibration?.gain ?? 1))
            if let note = session.relativeCaption {
                Text(note).font(.caption).foregroundStyle(.orange)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            } else if let range = session.calibration?.range {
                small("Calibration range", String(format: "%.0f to %.0f g", range.lowerBound, range.upperBound))
            }
            Spacer(minLength: 0)
        }
    }

    private func small(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption)
                .foregroundStyle(.tertiary)
            Text(value).font(.subheadline.monospacedDigit()).foregroundStyle(.primary)
        }
    }

    private var zone: some View {
        ZStack {
            LandingZone(onPressure: { stage, pressure in session.ingestPressure(stage: stage, pressure: pressure) },
                        onCenterChange: { actions.zoneCenter($0) })
            RoundedRectangle(cornerRadius: NativeMetrics.cardCornerRadius, style: .continuous)
                .strokeBorder(session.pointerOutside ? Color.orange : Color(nsColor: .separatorColor),
                              style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .allowsHitTesting(false)
            VStack(spacing: 4) {
                Text("Landing zone").font(.caption)
                    .foregroundStyle(.tertiary)
                Text(session.pointerOutside ? "Clicks will land in the app below" : "Clicks here do nothing")
                    .font(.caption)
                    .foregroundStyle(session.pointerOutside ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                if session.mode == .pressureEvent {
                    Text("Press in here").font(.caption).foregroundStyle(.secondary)
                }
            }
            .allowsHitTesting(false)
        }
        .frame(width: Self.zoneSize.width, height: Self.zoneSize.height)
        .accessibilityLabel("Landing zone. Clicks inside it do nothing.")
    }

    // MARK: Keys

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        if overlay != nil {
            if press.key == .escape { overlay = nil; return .handled }
            return .ignored
        }
        if press.modifiers.contains(.command), press.characters.lowercased() == "c" {
            if let text = session.copyText { actions.copy(text) }
            return .handled
        }
        guard press.modifiers.subtracting(.shift).isEmpty else { return .ignored }
        switch press.characters.lowercased() {
        case "t", " ": session.tare()
        case "h": session.toggleHold()
        case "l": log()
        case "u": session.toggleUnit()
        case "c": startCalibration()
        default: return .ignored
        }
        return .handled
    }

    private func log() {
        if session.logCurrent() != nil { overlay = .log }
    }

    private func startCalibration() {
        calibration = CalibrationModel(session: session)
        overlay = .calibrate
    }

    // MARK: Overlays

    @ViewBuilder private func overlayCard(_ overlay: Overlay) -> some View {
        ZStack {
            Rectangle().fill(.regularMaterial)
            VStack(alignment: .leading, spacing: 8) {
                switch overlay {
                case .calibrate: if let calibration { CalibrationSheet(model: calibration, close: dismiss) }
                case .check: if let check { CheckSheet(model: check, close: dismiss) }
                case .about: AboutSheet(close: dismiss)
                case .log: LogSheet(session: session, copy: actions.copy, close: dismiss)
                case .sensor: SensorSheet(session: session, copy: actions.copy, close: dismiss)
                }
            }
            .padding(NativeMetrics.padding)
        }
    }

    private func dismiss() { overlay = nil }

    /// About, Check and Sensor check: not keys, so they live beside the landing zone.
    private var menuOverlays: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Button("About") { overlay = .about }
            Button("Check") { check = CheckModel(session: session); overlay = .check }
            Button("Sensors") { overlay = .sensor }
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder private var logButton: some View {
        if session.log.isEmpty {
            EmptyView()
        } else {
            Button("Log (\(session.log.count))") { overlay = .log }
                .buttonStyle(.bordered)
        }
    }
}
