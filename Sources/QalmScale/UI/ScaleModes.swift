import QalmCore
import SwiftUI

// The modes that replace the right column (design spec 1.4): Check, Sensor check, History and
// About. The calibration wizard is in CalibrationWizard.swift.

/// Check with a known mass: measure, then a big signed error against the tolerance.
struct CheckMode: View {
    @Bindable var model: CheckModel
    var copy: (String) -> Void
    var close: () -> Void

    var body: some View {
        ScaleModeCard {
            ScaleModeHeader(title: "Check", close: close)
            ScaleMassPicker(selected: $model.selected, custom: $model.customText)
            if let result = model.result {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(String(format: "%+.1f g", result.error))
                        .font(.system(size: 28, weight: .semibold).monospacedDigit())
                    StatusBadge(result.passes ? "Pass" : "Fail", state: result.passes ? .normal : .warning)
                }
                Text(String(format: "tolerance ± %.1f g · read %.1f g", result.tolerance, result.measured))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                Text("Tare with your finger, place the mass, keep still, then measure. Nothing is saved.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if model.session.isRelative {
                Text("Relative only: calibrate first.").font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Copy line") { if let result = model.result { copy(result.summary) } }
                    .disabled(model.result == nil)
                Spacer(minLength: 0)
                Button("Measure") { model.measure() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canMeasure)
            }
            .controlSize(.small)
        }
    }
}

/// Sensor check: live counters and the copyable report. Counters only; no frames are kept.
struct SensorCheckMode: View {
    @Bindable var session: ScaleSession
    var copy: (String) -> Void
    var close: () -> Void

    var body: some View {
        let _ = session.reading.time        // refresh with every published reading
        let check = session.sensorCheck
        ScaleModeCard {
            ScaleModeHeader(title: "Sensor check", close: close)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                GridRow {
                    tile("Frames", "\(check.frames)")
                    tile("Rate", check.frameRate.map { String(format: "%.0f Hz", $0) } ?? "--")
                }
                GridRow {
                    tile("Max contacts", "\(check.maxContacts)")
                    tile("Raw", rawRange(check))
                }
            }
            if check.maybeSaturated {
                StatusBadge("Possible saturation", state: .caution)
            }
            ScrollView {
                Text(session.mode == .contactForce ? check.report : "The force stream is not running (relative mode).")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .padding(6)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            HStack {
                Spacer()
                Button("Copy report") { copy(check.report) }
                    .controlSize(.small)
            }
        }
    }

    private func rawRange(_ check: SensorCheck) -> String {
        guard let lo = check.minRaw, let hi = check.maxRaw else { return "--" }
        return String(format: "%.0f…%.0f", lo, hi)
    }

    private func tile(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.callout.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(width: 88, alignment: .leading)
    }
}

/// History: the persisted log, newest first, with rename, delete, stats, CSV and Clear.
struct HistoryMode: View {
    @Bindable var session: ScaleSession
    @Binding var selection: UUID?
    var copy: (String) -> Void
    var close: () -> Void
    @State private var confirmingClear = false

    var body: some View {
        ScaleModeCard {
            ScaleModeHeader(title: "History", trailing: "\(session.log.count)", close: close)
            if session.log.isEmpty {
                Spacer(minLength: 0)
                Text("Nothing logged yet. Press L on a stable reading.")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(session.log.reversed()) { entry in row(entry) }
                    }
                }
                Text(ScaleText.Stats(session.log).text(unit: session.unit))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            if confirmingClear {
                HStack(spacing: 6) {
                    Text("Clear all?").font(.caption)
                    Spacer(minLength: 0)
                    Button("Cancel") { confirmingClear = false }
                    Button("Clear", role: .destructive) {
                        session.clearLog()
                        selection = nil
                        confirmingClear = false
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
                .controlSize(.small)
            } else {
                HStack {
                    Button("Clear…") { confirmingClear = true }
                        .disabled(session.log.isEmpty)
                    Spacer(minLength: 0)
                    Button("Copy as CSV") { copy(ScaleText.csv(session.log)) }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.log.isEmpty)
                }
                .controlSize(.small)
            }
        }
    }

    private func row(_ entry: ScaleText.LogEntry) -> some View {
        HStack(spacing: 4) {
            TextField("Name", text: Binding(get: { entry.name }, set: { session.rename(entry.id, to: $0) }))
                .textFieldStyle(.plain)
                .font(.caption)
                .lineLimit(1)
            Spacer(minLength: 2)
            VStack(alignment: .trailing, spacing: 0) {
                Text(ScaleText.reading(grams: entry.grams, unit: session.unit) + (entry.plusMinus.map { String(format: " ± %.1f", $0) } ?? ""))
                    .font(.caption.monospacedDigit())
                Text(entry.date.formatted(date: .omitted, time: .shortened))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(selection == entry.id ? AnyShapeStyle(Color.accentColor.opacity(0.2)) : AnyShapeStyle(Color.clear),
                    in: RoundedRectangle(cornerRadius: NativeMetrics.rowCornerRadius, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { selection = entry.id }
        .contextMenu {
            Button("Delete", role: .destructive) { session.delete(entry.id) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selection == entry.id ? .isSelected : [])
        .accessibilityAction(named: "Delete") { session.delete(entry.id) }
    }
}

/// About this scale: the honest limits.
struct AboutMode: View {
    var close: () -> Void

    var body: some View {
        ScaleModeCard {
            ScaleModeHeader(title: "About this scale", close: close)
            Text(ScaleLimits.title).font(.callout.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(ScaleLimits.points, id: \.self) { point in
                        Text(point).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
