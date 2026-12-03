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
    static func status(_ state: ScaleState) -> String {
        switch state {
        case .idle: "Rest one fingertip on the empty trackpad."
        case .zeroing(let tooHard, let tooLight):
            tooHard ? "Touch more lightly." : (tooLight ? "Press a little more firmly." : "Hold still…")
        case .ready: "Ready. Set the item down near the middle of the trackpad, next to your finger."
        case .settling: "Settling…"
        case .locked: "Stable"
        case .tooHeavy: "Too heavy. Take it off (limit 500 g)."
        case .tooManyContacts: tooManyContacts
        case .lifted(let last):
            last == nil
                ? "Lifted too soon. Keep your finger down until it says Stable."
                : "Finger lifted. Last reading kept. Rest a finger on the empty pad to weigh again."
        }
    }

    static let tooManyContacts = "Use one finger only. Metal items can count as a touch — set them on a sheet of paper."
    static let paused = "Paused to save power. Click to resume."
    static let sensorsOff = "Weighing needs trackpad force sensing. Turn on Undocumented sensors in Settings > Sensors."
    /// One message for every "no force" cause: the session cannot tell a missing device from a
    /// failed start through `TrackpadForceProviding`.
    static let unavailable = "This Mac's built-in Force Touch trackpad isn't reporting force right now."
    static let noTouchHint = "No touch seen yet. Use the built-in trackpad with a bare fingertip."
    static let accuracy = "Roughly ±5 g, best between 20 and 300 g. Less accurate near the edges. Not for postage, medicine or trade."
    static let notCalibrated = " · Not calibrated"

    static func footer(calibrated: Bool) -> String { accuracy + (calibrated ? "" : notCalibrated) }
}

/// The scale panel: one big number, one status line, Tare and Calibrate…, the accuracy footer and
/// a close button. Calibration covers it as an in-window sheet.
struct ScalePanelView: View {
    @Bindable var session: ScaleSession
    var actions: ScalePanelActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let panelSize = CGSize(width: 360, height: 300)

    var body: some View {
        ZStack {
            main
            if session.calibration != nil {
                CalibrationSheet(session: session)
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
                    .help("Weigh a known reference twice to correct the scale")
            }
            .controlSize(.large)
            .disabled(session.availability != .ok)
            Divider()
            Text(ScaleCopy.footer(calibrated: session.isCalibrated))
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
        let number = reading.grams.map { session.unit.format($0) } ?? "—"
        let status = session.isPaused ? ScaleCopy.paused : ScaleCopy.status(reading.state)
        return VStack(spacing: 6) {
            Text(number)
                .font(.system(size: 56, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(reading.isDimmed || session.isPaused ? .secondary : .primary)
                .opacity(reading.isDimmed ? 0.6 : 1)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("Reading")
                .accessibilityValue(reading.grams == nil ? "none" : number)
            Text(status)
                .font(.body.weight(reading.isStable ? .semibold : .regular))
                .foregroundStyle(reading.isStable ? Color.accentColor : .primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.updatesFrequently)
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
