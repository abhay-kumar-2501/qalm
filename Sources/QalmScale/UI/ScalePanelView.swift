import AppKit
import QalmCore
import SwiftUI

/// What the panel's controller offers the view.
@MainActor struct ScalePanelActions {
    var copy: (String) -> Void
    var close: () -> Void
    var zoneCenter: (CGPoint) -> Void
}

/// A horizontal tape of grams under a fixed centre mark, drawn from tokens only.
struct ScaleTape: View {
    var grams: Double
    var accent: Bool
    @Environment(\.hudRendering) private var rendering

    static let pointsPerGram: CGFloat = 4
    static let minorEvery = 2.0
    static let majorEvery = 10.0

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
        let a11y = rendering.accessibility
        Canvas { context, size in
            let mid = size.width / 2
            let half = Double(mid / Self.pointsPerGram)
            for tick in Self.ticks(around: grams, halfSpan: half) {
                let x = mid + CGFloat(tick.grams - grams) * Self.pointsPerGram
                let length = tick.major ? HUDTickRuler.majorLength : HUDTickRuler.minorLength
                var path = Path()
                path.move(to: CGPoint(x: x, y: size.height - length))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path, with: .color(HUDColor.line(a11y)), lineWidth: HUDMetrics.hairline)
                if tick.major, tick.grams >= 0 {
                    let label = Text(String(Int(tick.grams))).font(HUDFont.micro)
                        .foregroundStyle(HUDColor.textTertiary)
                    context.draw(label, at: CGPoint(x: x, y: size.height - length - 7))
                }
            }
            var mark = Path()
            mark.move(to: CGPoint(x: mid, y: 0))
            mark.addLine(to: CGPoint(x: mid, y: size.height - HUDTickRuler.majorLength))
            context.stroke(mark, with: .color(accent ? HUDColor.accent : HUDColor.textSecondary),
                           lineWidth: HUDMetrics.dataStroke)
        }
        .frame(height: 28)
        .clipShape(RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
        .background(HUDColor.inset, in: RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous))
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
    @Environment(\.hudRendering) private var rendering

    enum Overlay: Equatable { case calibrate, check, about, log, sensor }

    static let panelSize = CGSize(width: 440, height: 380)
    static let zoneSize = CGSize(width: 200, height: 140)

    var body: some View {
        let a11y = rendering.accessibility
        ZStack {
            HUDPanel(title: "Scale", stateChip: stateChip, captions: [session.unit.rawValue.uppercased()],
                     status: HUDStatusLine(context: footer, keyHints: keyHints)) {
                content(a11y: a11y)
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
        .animation(HUDMotion.resolved(.fade, for: a11y), value: overlay)
    }

    // MARK: Header and footer

    private var stateChip: HUDStateChip {
        if session.isPaused { return HUDStateChip("PAUSED", state: .caution) }
        switch session.reading.phase {
        case .noContact: return HUDStateChip("NO CONTACT", state: .caution)
        case .settling: return HUDStateChip("SETTLING", state: .caution)
        case .tared: return HUDStateChip("TARED", state: .normal)
        case .weighing: return HUDStateChip("SETTLING", state: .caution)
        case .stable: return HUDStateChip("STABLE", state: .normal)
        case .overRange: return HUDStateChip("OVER RANGE", state: .warning)
        }
    }

    private var footer: String {
        let rate = session.frameRate.map { String(format: " · %.0f Hz", $0) } ?? ""
        switch session.mode {
        case .contactForce: return "SRC MultitouchSupport\(rate) · X"
        case .pressureEvent: return "SRC NSEvent pressureChange · P"
        }
    }

    private var keyHints: [HUDKeyHint] {
        [HUDKeyHint(keys: ["T"], action: "TARE"), HUDKeyHint(keys: ["H"], action: "HOLD"),
         HUDKeyHint(keys: ["L"], action: "LOG"), HUDKeyHint(keys: ["U"], action: "UNIT"),
         HUDKeyHint(keys: ["C"], action: "CAL"), HUDKeyHint(keys: ["Esc"], action: "CLOSE")]
    }

    // MARK: Content

    private func content(a11y: HUDAccessibility) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            hero(a11y: a11y)
            if session.isRelative {
                HUDBarGauge(level: session.relativeLevel, tint: .accent, label: "Relative pressure")
                    .frame(height: 28)
            } else {
                ScaleTape(grams: session.heroGrams ?? 0,
                          accent: session.reading.phase == .stable)
            }
            lamps
            readouts(a11y: a11y)
            HStack(alignment: .bottom, spacing: 8) {
                logButton.frame(width: 96, alignment: .leading)
                zone(a11y: a11y)
                menuOverlays.frame(width: 96, alignment: .trailing)
            }
        }
        .padding(HUDMetrics.cardPadding)
    }

    private func hero(a11y: HUDAccessibility) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if session.isPaused {
                Text("Paused. Touch to resume")
                    .font(HUDFont.value).foregroundStyle(HUDColor.caution)
            } else if session.reading.phase == .overRange {
                Text("OVER RANGE").font(HUDFont.hero).foregroundStyle(HUDColor.warning)
            } else if let grams = session.heroGrams {
                let digits = ScaleDigits.format(grams: grams, unit: session.unit)
                let dim = session.reading.phase == .stable || session.held != nil
                if session.isRelative {
                    Text(String(format: "%.2f", session.relativeLevel))
                        .font(HUDFont.hero).foregroundStyle(HUDColor.textPrimary)
                    Text("REL").font(HUDFont.body).foregroundStyle(HUDColor.secondaryText(a11y))
                } else {
                    (Text(digits.lead).foregroundStyle(HUDColor.textPrimary)
                        + Text(digits.last).foregroundStyle(dim ? HUDColor.textPrimary : HUDColor.textTertiary))
                        .font(HUDFont.hero).monospacedDigit()
                    Text(digits.unit).font(HUDFont.body).foregroundStyle(HUDColor.secondaryText(a11y))
                    trendGlyph(a11y: a11y)
                    if session.held != nil { HUDChip("HOLD", tint: .accent) }
                    if let pm = session.plusMinus {
                        Text(String(format: "± %.1f g", pm)).font(HUDFont.micro)
                            .foregroundStyle(HUDColor.secondaryText(a11y))
                    }
                }
            } else {
                Text(prompt).font(HUDFont.body).foregroundStyle(HUDColor.secondaryText(a11y))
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

    @ViewBuilder private func trendGlyph(a11y: HUDAccessibility) -> some View {
        switch session.trend {
        case .rising: Text("↑").font(HUDFont.label).foregroundStyle(HUDColor.secondaryText(a11y))
        case .falling: Text("↓").font(HUDFont.label).foregroundStyle(HUDColor.secondaryText(a11y))
        case .steady: EmptyView()
        }
    }

    private var lamps: some View {
        HStack(spacing: 6) {
            HUDChip("CONTACT", tint: session.reading.contacts > 0 ? .accent : .primary)
            HUDChip("STABLE", tint: session.reading.isStable ? .normal : .primary)
            HUDChip("TARED", tint: session.reading.tare != nil ? .normal : .primary)
            HUDChip(session.needsRecheck ? "RE-CHECK CAL" : "CAL",
                    tint: session.calibration == nil ? .primary : (session.needsRecheck ? .caution : .normal))
            if session.pointerOutside {
                HUDChip("POINTER OUTSIDE", tint: .caution, glyph: "▲")
            }
            Spacer(minLength: 0)
        }
    }

    private func readouts(a11y: HUDAccessibility) -> some View {
        HStack(alignment: .top, spacing: 14) {
            small("RAW", String(format: "%.1f", session.reading.filtered))
            small("TARE", session.reading.tare.map { String(format: "%.1f", $0) } ?? "--")
            small("CONTACTS", "\(session.reading.contacts)")
            small("GAIN", String(format: "%.3f", session.calibration?.gain ?? 1))
            if let note = session.relativeCaption {
                Text(note).font(HUDFont.micro).foregroundStyle(HUDColor.caution)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            } else if let range = session.calibration?.range {
                small("CAL RANGE", String(format: "%.0f to %.0f g", range.lowerBound, range.upperBound))
            }
            Spacer(minLength: 0)
        }
    }

    private func small(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(HUDFormat.label(label)).font(HUDFont.micro).tracking(HUDFont.labelTracking)
                .foregroundStyle(HUDColor.textTertiary)
            Text(value).font(HUDFont.label).monospacedDigit().foregroundStyle(HUDColor.textPrimary)
        }
    }

    private func zone(a11y: HUDAccessibility) -> some View {
        ZStack {
            LandingZone(onPressure: { stage, pressure in session.ingestPressure(stage: stage, pressure: pressure) },
                        onCenterChange: { actions.zoneCenter($0) })
            RoundedRectangle(cornerRadius: HUDMetrics.radiusCard, style: .continuous)
                .strokeBorder(session.pointerOutside ? HUDColor.caution : HUDColor.line(a11y),
                              style: StrokeStyle(lineWidth: HUDMetrics.hairline, dash: [4, 3]))
                .allowsHitTesting(false)
            VStack(spacing: 4) {
                Text("LANDING ZONE").font(HUDFont.micro).tracking(HUDFont.labelTracking)
                    .foregroundStyle(HUDColor.textTertiary)
                Text(session.pointerOutside ? "Clicks will land in the app below" : "Clicks here do nothing")
                    .font(HUDFont.micro)
                    .foregroundStyle(session.pointerOutside ? HUDColor.caution : HUDColor.textTertiary)
                if session.mode == .pressureEvent {
                    Text("Press in here").font(HUDFont.micro).foregroundStyle(HUDColor.secondaryText(a11y))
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
            HUDColor.panel.opacity(0.94)
            VStack(alignment: .leading, spacing: 8) {
                switch overlay {
                case .calibrate: if let calibration { CalibrationSheet(model: calibration, close: dismiss) }
                case .check: if let check { CheckSheet(model: check, close: dismiss) }
                case .about: AboutSheet(close: dismiss)
                case .log: LogSheet(session: session, copy: actions.copy, close: dismiss)
                case .sensor: SensorSheet(session: session, copy: actions.copy, close: dismiss)
                }
            }
            .padding(HUDMetrics.cardPadding)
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
        .buttonStyle(HUDButtonStyle(.secondary))
    }

    @ViewBuilder private var logButton: some View {
        if session.log.isEmpty {
            EmptyView()
        } else {
            Button("Log (\(session.log.count))") { overlay = .log }
                .buttonStyle(HUDButtonStyle(.secondary))
        }
    }
}
