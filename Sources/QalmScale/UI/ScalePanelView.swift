import AppKit
import QalmCore
import SwiftUI

/// What the panel's controller offers the view.
@MainActor struct ScalePanelActions {
    var copy: (String) -> Void
    var close: () -> Void
    var zoneCenter: (CGPoint) -> Void
}

/// The modes that replace the right column; the pad diagram never moves.
enum ScalePanelMode: Equatable {
    case calibrate, check, sensor, history, about
}

/// The Scale panel as a bench instrument (design spec 1.3), 580 × 520: header, hero and stability
/// dial, confidence tape, pad diagram (the landing zone) beside the contacts and signal cards,
/// action bar and footer. A thin composition of the parts in this folder.
struct ScalePanelView: View {
    @Bindable var session: ScaleSession
    var actions: ScalePanelActions

    @State private var mode: ScalePanelMode?
    @State private var calibration: CalibrationModel?
    @State private var check: CheckModel?
    @State private var historySelection: UUID?
    @State private var showsInspector = false
    @State private var stableCount = 0
    @State private var lastAnnouncement = Date.distantPast
    @State private var screenPointsPerMillimeter: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scaleInertRendering) private var inert

    static let panelSize = CGSize(width: 580, height: 520)
    /// The landing zone is the pad diagram.
    static let zoneSize = PadGeometry.frame
    /// The diagram's centre in panel coordinates (bottom-left origin) from the fixed layout: the
    /// first guess before the zone reports its real centre (D10).
    static let firstGuessZoneCenter = CGPoint(x: 16 + PadGeometry.frame.width / 2,
                                              y: panelSize.height - (216 + PadGeometry.frame.height / 2))
    static let outerPadding: CGFloat = 16
    static let rightColumnWidth: CGFloat = 212

    /// `initialMode` and the models let tests and renders open the panel in a mode.
    init(session: ScaleSession, actions: ScalePanelActions, initialMode: ScalePanelMode? = nil,
         calibration: CalibrationModel? = nil, check: CheckModel? = nil) {
        self.session = session
        self.actions = actions
        _mode = State(initialValue: initialMode)
        if initialMode == .calibrate { _calibration = State(initialValue: calibration ?? CalibrationModel(session: session)) }
        if initialMode == .check { _check = State(initialValue: check ?? CheckModel(session: session)) }
    }

    var body: some View {
        NativePanel(footer: PanelFooter(context: footer, keyHints: keyHints)) {
            VStack(alignment: .leading, spacing: 0) {
                header.frame(height: 28)
                Spacer().frame(height: 12)
                heroRow.frame(height: ScaleHeroView.size.height)
                Spacer().frame(height: 8)
                tape
                Spacer().frame(height: 12)
                HStack(alignment: .top, spacing: 16) {
                    diagram
                    rightColumn
                        .frame(width: Self.rightColumnWidth, height: PadGeometry.frame.height, alignment: .top)
                }
                Spacer().frame(height: 12)
                actionBar.frame(height: 32)
            }
            .padding(.horizontal, Self.outerPadding)
            .padding(.top, Self.outerPadding)
        }
        .frame(width: Self.panelSize.width, height: Self.panelSize.height)
        .background {
            if !inert { PointerTracker { session.setPointerOutside($0) } }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in handleKey(press) }
        .onChange(of: session.reading.phase) { old, phase in
            calibration?.phaseChanged(phase)
            if phase == .stable, old != .stable { enteredStable() }
        }
        .onChange(of: session.reading) { _, reading in calibration?.readingChanged(reading) }
        .onAppear { screenPointsPerMillimeter = ScreenMetrics.pointsPerMillimeter(NSScreen.main) }
        .animation(reduceMotion ? nil : .default, value: mode)
    }

    // MARK: Header

    private var header: some View {
        let badge = ScaleBadge.make(phase: session.reading.phase, paused: session.isPaused,
                                    liftedOff: session.liftOffDetected, needsTare: session.awaitingTare)
        return HStack(spacing: 8) {
            Text("Scale").font(.headline)
            HStack(spacing: 4) {
                Image(systemName: badge.symbol).foregroundStyle(badge.state.color)
                Text(badge.text).foregroundStyle(.secondary)
            }
            .font(.caption)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(badge.state == .normal ? badge.text : "\(badge.text), \(badge.state.title)")
            Spacer(minLength: 8)
            Picker("Unit", selection: $session.unit) {
                ForEach(ScaleUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 132)
            .accessibilityLabel("Unit")
            Button {
                showsInspector.toggle()
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .help("Inspector")
            .accessibilityLabel("Inspector")
            .popover(isPresented: $showsInspector, arrowEdge: .bottom) {
                ScaleInspector(session: session, maxRaw: session.maxRawLimit) {
                    showsInspector = false
                    mode = .about
                }
            }
        }
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: Hero row

    @ViewBuilder private var heroRow: some View {
        if mode == .calibrate, let calibration {
            HStack(alignment: .center, spacing: 16) {
                CalibrationStepHeader(model: calibration)
                // The tare step shows its own dial in the right column.
                if calibration.flow.step != .tare, !session.isRelative { dialSlot }
            }
        } else {
            HStack(alignment: .center, spacing: 16) {
                ScaleHeroView(session: session, log: logLastStable)
                dialSlot
            }
        }
    }

    @ViewBuilder private var dialSlot: some View {
        if session.isRelative {
            Gauge(value: min(max(session.relativeLevel, 0), 1)) { EmptyView() }
                .gaugeStyle(.linearCapacity)
                .tint(Color.accentColor)
                .frame(width: 80)
                .rotationEffect(.degrees(-90))
                .frame(width: 92, height: 92)
                .accessibilityLabel("Relative pressure")
                .accessibilityValue(String(format: "%.2f", session.relativeLevel))
        } else {
            StabilityDial(noise: session.reading.noise, limit: session.reading.noiseLimit,
                          settleProgress: session.reading.settleProgress, isStable: session.reading.isStable,
                          stableCount: stableCount, isActive: dialActive)
        }
    }

    private var dialActive: Bool {
        !session.isPaused && session.reading.phase != .noContact && session.reading.phase != .overRange
    }

    // MARK: Tape

    @ViewBuilder private var tape: some View {
        if session.isRelative {
            Label("No gram scale in relative mode. Calibrate with a known mass to weigh in grams.",
                  systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
            .frame(height: ConfidenceTapeGeometry.size.height)
            .frame(maxWidth: .infinity)
            .scaleCard(padding: 0)
            .accessibilityHidden(true)
        } else if session.heroGrams == nil, let guidance = session.guidance {
            // No number to show: say why instead of drawing a tape that reads 0 g.
            Label(guidance.title, systemImage: session.liftOffDetected ? "hand.raised" : "hand.point.up.left")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .frame(height: ConfidenceTapeGeometry.size.height)
                .frame(maxWidth: .infinity)
                .scaleCard(padding: 0)
                .accessibilityHidden(true)
        } else {
            ConfidenceTape(grams: session.heroGrams ?? 0, plusMinus: session.plusMinus,
                           noise: session.reading.noise, lockGrams: session.lastStable?.grams,
                           accent: session.reading.isStable)
        }
    }

    // MARK: Diagram and right column

    private var diagram: some View {
        let ghost = mode == .calibrate ? calibration?.currentMass : nil
        let pulse: Bool = {
            if mode == .calibrate, case .tare = calibration?.flow.step { return true }
            return false
        }()
        return PadDiagram(geometry: PadGeometry(surface: session.surface), contacts: session.contacts,
                          centerOfPressure: session.centerOfPressure, phase: session.reading.phase,
                          pointerOutside: session.pointerOutside, isFallback: session.mode == .pressureEvent,
                          relativeLevel: session.relativeLevel, gain: gain, calibrated: session.isCalibrated,
                          ghostDiameter: ghost?.diameterMillimeters, ghostName: ghost?.name, pulseCorner: pulse,
                          screenPointsPerMillimeter: screenPointsPerMillimeter,
                          onPressure: { stage, pressure in session.ingestPressure(stage: stage, pressure: pressure) },
                          onCenterChange: { actions.zoneCenter($0) })
    }

    private var gain: Double { session.isCalibrated ? (session.calibration?.gain ?? 1) : 1 }

    @ViewBuilder private var rightColumn: some View {
        switch mode {
        case .calibrate:
            if let calibration { CalibrationWizardColumn(model: calibration, stableCount: stableCount, close: leaveMode) }
        case .check:
            if let check { CheckMode(model: check, copy: actions.copy, close: leaveMode) }
        case .sensor:
            SensorCheckMode(session: session, copy: actions.copy, close: leaveMode)
        case .history:
            HistoryMode(session: session, selection: $historySelection, copy: actions.copy, close: leaveMode)
        case .about:
            AboutMode(close: leaveMode)
        case nil:
            VStack(spacing: 8) {
                ContactsCard(contacts: session.contacts, count: session.reading.contacts,
                             centerOfPressure: session.centerOfPressure.map {
                                 PadGeometry(surface: session.surface).centerOfPressureText($0)
                             },
                             gain: gain, calibrated: session.isCalibrated,
                             note: session.mode == .pressureEvent ? "Not reported by pressure events" : nil)
                SignalCard(trace: session.trace, lockGrams: session.lastStable?.grams)
            }
            .transition(.opacity)
        }
    }

    // MARK: Action bar

    private var actionBar: some View {
        HStack(spacing: 8) {
            Button { session.tare() } label: { Label("Tare", systemImage: "scope") }
                .help("Tare (Space): zero with only your finger on the trackpad")
                .disabled(!dialActive)
            Button { session.toggleHold() } label: {
                Label(session.held == nil ? "Hold" : "Release", systemImage: "pause.rectangle")
            }
            .disabled(session.held == nil && session.heroGrams == nil)
            Button { log() } label: { Label("Log", systemImage: "plus.rectangle.on.rectangle") }
                .disabled(!(session.reading.phase == .stable || session.held != nil))
            Spacer(minLength: 4)
            Button { startCalibration() } label: { Label("Calibrate", systemImage: "ruler") }
            Button { mode = mode == .history ? nil : .history } label: {
                Label(session.log.isEmpty ? "History" : "History \(session.log.count)", systemImage: "clock.arrow.circlepath")
            }
            Menu {
                Button("Check with a known mass") { check = CheckModel(session: session); mode = .check }
                Button("Sensor check") { mode = .sensor }
                Button("About this scale") { mode = .about }
                Divider()
                Button("Copy reading") { if let text = session.copyText { actions.copy(text) } }
                    .keyboardShortcut("c", modifiers: .command)
                    .disabled(session.copyText == nil)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More")
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }

    // MARK: Footer

    private var footer: String {
        var parts: [String]
        switch session.mode {
        case .contactForce: parts = ["MultitouchSupport"]
        case .pressureEvent: parts = ["NSEvent pressure"]
        }
        if let rate = session.frameRate { parts.append(String(format: "%.0f Hz", rate)) }
        if let surface = session.surface {
            let size = PadGeometry(surface: surface)
            parts.append(size.knowsSize
                         ? String(format: "%.1f × %.1f mm", surface.widthMillimeters, surface.heightMillimeters)
                         : surface.label)
        }
        return parts.joined(separator: " · ")
    }

    private var keyHints: [KeyHint] {
        [KeyHint(keys: ["Space"], action: "Tare"), KeyHint(keys: ["H"], action: "Hold"),
         KeyHint(keys: ["L"], action: "Log"), KeyHint(keys: ["U"], action: "Unit"),
         KeyHint(keys: ["C"], action: "Calibrate"), KeyHint(keys: ["⎋"], action: mode == nil ? "Close" : "Back")]
    }

    // MARK: Keys

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        if press.key == .escape {
            guard mode != nil else { return .ignored }     // the panel closes on Esc
            leaveMode()
            return .handled
        }
        if press.modifiers.contains(.command) {
            guard press.characters.lowercased() == "c" else { return .ignored }
            if let text = session.copyText { actions.copy(text) }
            return .handled
        }
        if press.key == .return { return primaryAction() ? .handled : .ignored }
        if mode == .history, press.key == .delete || press.key == .deleteForward, let id = historySelection {
            session.delete(id)
            historySelection = nil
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

    /// Return: the primary button of the current mode.
    private func primaryAction() -> Bool {
        switch mode {
        case .calibrate:
            guard let calibration else { return false }
            switch calibration.flow.step {
            case .tare: calibration.continueFromTare()
            case .placeMass, .repeatMass: calibration.capture()
            case .review: calibration.finish()
            case .finished: leaveMode()
            case .rejected: calibration.restart()
            }
            return true
        case .check:
            check?.measure()
            return true
        case .sensor, .history, .about, nil:
            return false
        }
    }

    // MARK: Actions

    private func log() {
        if session.logCurrent() != nil { mode = .history }
    }

    private func logLastStable() {
        if session.logLastStable() != nil { mode = .history }
    }

    private func startCalibration() {
        calibration = CalibrationModel(session: session)
        mode = .calibrate
    }

    private func leaveMode() {
        mode = nil
        calibration = nil
        check = nil
        historySelection = nil
    }

    /// The seal bounces once and VoiceOver hears the value (at most one announcement per 2 s).
    private func enteredStable() {
        stableCount += 1
        let now = Date()
        guard now.timeIntervalSince(lastAnnouncement) >= 2, let grams = session.heroGrams, !session.isRelative else { return }
        lastAnnouncement = now
        let digits = ScaleDigits.format(grams: grams, unit: session.unit)
        AccessibilityNotification.Announcement("\(digits.text) \(session.unit.spoken), stable").post()
    }
}
