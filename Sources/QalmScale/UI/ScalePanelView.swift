import AppKit
import QalmCore
import SwiftUI

/// What the panel's controller offers the view.
@MainActor struct ScalePanelActions {
    var copy: (String) -> Void
    var close: () -> Void
    var openSettings: () -> Void
}

/// Every sentence the panel shows, in one place (spec 9.2, 9.6).
enum ScaleCopy {
    static func status(_ state: ScaleState, unit: ScaleUnit = .grams) -> String {
        switch state {
        case .idle: "Rest one fingertip on the empty trackpad."
        case .zeroing(let tooHard, let tooLight):
            tooHard ? "Touch more lightly." : (tooLight ? "Press a little more firmly." : "Hold still…")
        case .ready: "Ready. Set the item down near the middle of the trackpad, next to your finger."
        case .settling: "Settling…"
        case .tooShaky: "Too shaky. Rest your wrist and touch lightly."
        case .locked: "Stable"
        case .over(let limit): "Over \(unit.format(limit)). Take it off."
        case .hold(let paperCup): paperCup ? paperCupHint : "Hand off the pad — waiting…"
        case .liftAll: liftAll
        case .lifted(let last):
            last == nil
                ? "Lifted too soon. Keep your finger down until it says Stable."
                : "Finger lifted. Last reading kept. Rest a finger on the empty pad to weigh again."
        }
    }

    static let liftAll = "Lift everything, then rest one finger."
    /// An extra contact for over 3 s: coins in the hand, or the other hand.
    static let paperCupHint = "A metal item counts as a touch. Put it in a paper cup."
    static let paused = "Paused to save power. Click to resume."
    static let sensorsOff = "Weighing needs trackpad force sensing. Turn on Undocumented sensors in Settings > Sensors."
    /// One message for every "no force" cause: the session cannot tell a missing device from a
    /// failed start through `TrackpadForceProviding`.
    static let unavailable = "This Mac's built-in Force Touch trackpad isn't reporting force right now."
    static let noTouchHint = "No touch seen yet. Use the built-in trackpad with a bare fingertip."
    static let accuracy = "Roughly ±5 g, best between 20 and 300 g. Less accurate near the edges. Not for postage, medicine or trade."
    static let notCalibrated = "Not calibrated"

    /// "Calibrated · Dec 9, 2026 · up to 300 g" or "Not calibrated" (readings are then "≈", capped at 300 g).
    static func calibrationLine(_ record: CalibrationRecord?, unit: ScaleUnit = .grams) -> String {
        guard let record else { return notCalibrated }
        return "Calibrated · \(date(record.date)) · up to \(unit.format(record.rangeLimit))"
    }

    /// "Dec 9, 2026", in the user's own date style.
    static func date(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    /// Settings > Scale: "10 and 20 × US nickel (50 g and 100 g)". A record moved over from the
    /// previous version names its own load ("10 US nickels (50 g)").
    static func measuredWith(_ record: CalibrationRecord, unit: ScaleUnit = .grams) -> String {
        let loads = record.points.map { unit.format($0.grams) }.joined(separator: " and ")
        guard record.perStep > 1 else { return "\(record.item) (\(loads))" }
        let counts = record.points.indices.map { "\(record.perStep * ($0 + 1))" }.joined(separator: " and ")
        return "\(counts) × \(record.item) (\(loads))"
    }

    /// What VoiceOver says when a calibration step is done: the step, never the raw reading
    /// (the engine reads raw units, not grams, while calibrating).
    static func announcement(for flow: CalibrationFlow) -> String? {
        let noun = flow.coin.plural
        let n = flow.perStep
        switch flow.step {
        case .setup: return nil
        case .running(.zero): return flow.restartNote
        case .running(.first): return "Zero set. Pour in \(n) \(noun)."
        case .running(.second): return "\(n) \(noun) measured. Pour in \(n) more."
        case .running(.back): return "\(n * 2) \(noun) measured. Take them all out."
        case .result(.accepted): return "Calibrated."
        case .result(.failed(let failure)): return failure.message
        }
    }
}

/// The scale panel: one big number, one status line, Tare and Calibrate…, the accuracy footer and
/// a close button. Calibration covers it as an in-window sheet.
struct ScalePanelView: View {
    @Bindable var session: ScaleSession
    var actions: ScalePanelActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let panelSize = CGSize(width: 360, height: 420)

    var body: some View {
        ZStack {
            main
            if session.calibration != nil {
                CalibrationSheet(session: session, close: actions.close)
                    .transition(.opacity)
            }
        }
        .frame(width: Self.panelSize.width, height: Self.panelSize.height)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { handleKey($0) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: session.calibration != nil)
    }

    // MARK: Main

    private var main: some View {
        VStack(spacing: 10) {
            header
            Spacer(minLength: 0)
            if session.availability == .ok {
                reading
            } else {
                fallback
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Button("Tare") { session.tare() }
                    .help("Zero with only your finger on the trackpad (T or Space)")
                Button("Calibrate…") { session.beginCalibration() }
                    .help("Weigh coins of a known weight to correct the scale")
            }
            .controlSize(.large)
            .disabled(session.availability != .ok)
            Divider()
            VStack(spacing: 2) {
                Text(ScaleCopy.calibrationLine(session.record, unit: session.unit))
                    .font(.caption.weight(.semibold))
                    .accessibilityLabel("Calibration")
                Text(ScaleCopy.accuracy)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .contentShape(Rectangle())
        .onTapGesture { if session.isPaused { session.resume() } }
    }

    private var header: some View {
        HStack {
            Label("Trackpad scale", systemImage: "scalemass")
                .font(.headline)
                .foregroundStyle(.secondary)
            Spacer()
            Menu {
                Button("Calibrate…") { session.beginCalibration() }
                Button("Reset to default") { session.resetCalibration() }
                    .disabled(!session.isCalibrated)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14))
                    .frame(width: 22, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(session.availability != .ok)
            .accessibilityLabel("More")
            .help("Calibrate, or reset to the default")
            Button(action: actions.close) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Close")
            .help("Close (Esc or ⌘W)")
        }
    }

    private var reading: some View {
        let reading = session.reading
        let number = session.numberText
        let status = session.isPaused ? ScaleCopy.paused : ScaleCopy.status(reading.state, unit: session.unit)
        return VStack(spacing: 6) {
            Text(number)
                .font(.system(size: 56, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(reading.isDimmed || session.isPaused ? .secondary : .primary)
                .opacity(reading.isDimmed ? 0.6 : 1)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("Reading")
                .accessibilityValue(number == "—" ? "none" : number)
            HStack(spacing: 8) {
                if HoldStillRing.shows(reading.state), !session.isPaused { HoldStillRing(progress: reading.progress) }
                Text(status)
                    .font(.body.weight(reading.isStable ? .semibold : .regular))
                    .foregroundStyle(reading.isStable ? Color.accentColor : .primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if session.showsNoTouchHint {
                Text(ScaleCopy.noTouchHint)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var fallback: some View {
        VStack(spacing: 10) {
            Image(systemName: "hand.raised.slash")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text(session.availability == .sensorsOff ? ScaleCopy.sensorsOff : ScaleCopy.unavailable)
                .font(.body)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if session.availability == .sensorsOff {
                Button("Open Settings", action: actions.openSettings)
            }
        }
    }

    // MARK: Keys

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        if press.key == .escape {
            if !session.escape() { actions.close() }
            return .handled
        }
        if press.modifiers.contains(.command) {
            switch press.characters.lowercased() {
            case "c":
                if let text = session.copyText { actions.copy(text) }
                return .handled
            case "w":
                actions.close()
                return .handled
            default:
                return .ignored
            }
        }
        guard session.calibration == nil, press.modifiers.subtracting(.shift).isEmpty else { return .ignored }
        if press.key == .space || press.characters.lowercased() == "t" {
            session.tare()
            return .handled
        }
        return .ignored
    }
}

/// The "Hold still" ring: fills as the value stays steady for the window it needs.
struct HoldStillRing: View {
    let progress: Double

    /// Drawn while zeroing or settling, where holding still is what is asked.
    static func shows(_ state: ScaleState) -> Bool {
        switch state {
        case .zeroing(false, false), .settling, .tooShaky: true
        default: false
        }
    }

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 3)
            Circle()
                .trim(from: 0, to: max(0.02, progress))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 18, height: 18)
        .accessibilityLabel("Hold still")
        .accessibilityValue("\(Int(progress * 100)) percent")
    }
}
