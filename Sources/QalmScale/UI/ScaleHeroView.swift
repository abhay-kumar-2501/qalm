import QalmCore
import SwiftUI

/// The hero (design spec 1.3, 440 × 92): the reading in 64 pt digits with the last digit dimmed
/// while settling, the unit, trend and Hold tag; then the ± and the two other units with the
/// last-stable chip. Replaced by plain guidance whenever there is no number to show (no finger,
/// "Lift-off detected", "Press Tare", weighing unavailable), Resume while paused, "Over range",
/// and the relative level in relative mode. One accessibility element.
struct ScaleHeroView: View {
    @Bindable var session: ScaleSession
    var log: () -> Void

    static let size = CGSize(width: 440, height: 92)
    static let noContactPrompt = ScaleSession.restGuidance

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { if session.isPaused { session.resume() } }
            .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var content: some View {
        if session.isPaused {
            VStack(alignment: .leading, spacing: 10) {
                Text("Paused. Click to resume.").font(.title3).foregroundStyle(.secondary)
                Button("Resume") { session.resume() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        } else if session.reading.phase == .overRange {
            Text("Over range")
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(.red)
                .accessibilityLabel("Over range. Remove some weight.")
        } else if session.isRelative, session.reading.phase != .noContact {
            relative
        } else if let grams = session.heroGrams {
            reading(grams)
        } else {
            let guidance = session.guidance ?? ("No finger on the trackpad", Self.noContactPrompt)
            VStack(alignment: .leading, spacing: 4) {
                Text(guidance.title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(session.liftOffDetected || session.unavailableMessage != nil
                                     ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                Text(guidance.text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: The reading

    private func reading(_ grams: Double) -> some View {
        let digits = ScaleDigits.format(grams: grams, unit: session.unit)
        let settled = session.reading.isStable || session.held != nil
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                (Text(digits.lead).foregroundStyle(.primary)
                    + Text(digits.last).foregroundStyle(settled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary)))
                    .font(.system(size: 64, weight: .semibold))
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText(value: grams))
                    .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: digits.text)
                    .lineLimit(1)
                Text(digits.unit).font(.title2).foregroundStyle(.secondary)
                trend
                if session.held != nil { TagLabel("Hold", tint: .accent) }
            }
            .frame(height: 62, alignment: .bottom)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Reading")
            .accessibilityValue(spokenReading(digits))
            HStack(spacing: 8) {
                secondary(grams)
                Spacer(minLength: 4)
                if let lock = session.lastStable { LastStableChip(lock: lock, unit: session.unit, log: log) }
            }
            .frame(height: 24)
        }
    }

    @ViewBuilder private var trend: some View {
        switch session.trend {
        case .rising:
            Image(systemName: "arrow.up").font(.title3).foregroundStyle(.secondary).accessibilityLabel("Rising")
        case .falling:
            Image(systemName: "arrow.down").font(.title3).foregroundStyle(.secondary).accessibilityLabel("Falling")
        case .steady:
            EmptyView()
        }
    }

    /// `± 2.0 g · 0.825 oz · 117.0 ct`: the ± in grams, then the units not selected.
    private func secondary(_ grams: Double) -> some View {
        var parts: [String] = []
        if let pm = session.plusMinus { parts.append(String(format: "± %.1f g", pm)) }
        for unit in ScaleUnit.allCases where unit != session.unit {
            parts.append(ScaleText.reading(grams: grams, unit: unit))
        }
        return Text(parts.joined(separator: " · "))
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }

    private func spokenReading(_ digits: ScaleDigits) -> String {
        var text = "\(digits.text) \(session.unit.spoken), \(session.reading.isStable ? "stable" : "settling")"
        if session.held != nil { text += ", held" }
        if let pm = session.plusMinus { text += String(format: ", plus or minus %.1f grams", pm) }
        return text
    }

    // MARK: Relative mode

    private var relative: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: "%.2f", session.relativeLevel))
                    .font(.system(size: 64, weight: .semibold))
                    .monospacedDigit()
                Text("rel").font(.title2).foregroundStyle(.secondary)
            }
            .frame(height: 62, alignment: .bottom)
            if let caption = session.relativeCaption {
                Text(caption)
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Relative pressure, not a weight")
        .accessibilityValue(String(format: "%.2f", session.relativeLevel))
    }
}

/// "Last stable 23.4 g ± 2.0 · 14:02" with a Log button, in a 22 pt capsule.
struct LastStableChip: View {
    var lock: ScaleLock
    var unit: ScaleUnit
    var log: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary)
            Text(text).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            Button("Log", action: log)
                .buttonStyle(.borderless)
                .font(.caption.weight(.medium))
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(height: 22)
        .background(.quaternary, in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        var value = "Last stable " + ScaleText.reading(grams: lock.grams, unit: unit)
        if let pm = lock.plusMinus { value += String(format: " ± %.1f", pm) }
        return value + " · " + lock.date.formatted(date: .omitted, time: .shortened)
    }
}
