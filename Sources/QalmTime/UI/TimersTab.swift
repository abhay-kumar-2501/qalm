import QalmCore
import SwiftUI

/// Timers: the countdown dial (or setter) with the entry row and presets on the left, the
/// running and finished timers on the right (design spec 2.4).
struct TimersTab: View {
    @Bindable var model: TimePanelModel
    @FocusState private var entryFocused: Bool

    static let presets = RecentDurations.presetMinutes

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 14) {
                CountdownDial(model: model)
                entryRow
                chips
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            .frame(width: TimePanelView.instrumentWidth)
            Divider()
            detail
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onKeyPress(.space) {
            guard !entryFocused, model.selectedTimer != nil else { return .ignored }
            model.togglePauseSelected()
            return .handled
        }
        .onKeyPress(.delete) {
            guard !entryFocused, model.selectedTimer != nil else { return .ignored }
            model.cancelSelected()
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "+=")) { _ in
            guard !entryFocused, model.selectedTimer != nil else { return .ignored }
            model.addMinuteSelected()
            return .handled
        }
    }

    // MARK: Entry

    private var entryRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TextField("5m tea", text: $model.entryText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .focused($entryFocused)
                    .onSubmit { model.startEntry() }
                    .accessibilityLabel("Timer length and name")
                Button("Start") { model.startEntry() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.book.isFull)
            }
            Text(model.entryError ?? " ")
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(1)
                .accessibilityHidden(model.entryError == nil)
        }
        .frame(width: 280, alignment: .leading)
    }

    private var chips: some View {
        ChipFlow(spacing: 6) {
            ForEach(Self.presets, id: \.self) { minutes in
                Button("\(minutes) min") { model.startPreset(minutes: minutes) }
                    .accessibilityLabel("Start \(TimeText.spoken(Double(minutes) * 60))")
            }
            ForEach(model.recents, id: \.self) { seconds in
                Button(TimeText.length(seconds)) { model.startRecent(seconds) }
                    .accessibilityLabel("Start \(TimeText.spoken(seconds)), recent")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(model.book.isFull)
        .frame(width: 290)
    }

    // MARK: Detail

    private var detail: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Timers")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(model.book.timers.count) of \(TimerBook.maxTimers)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if model.book.timers.isEmpty && model.finished.isEmpty {
                        Text("No timers. Drag the dial or type a length.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 120)
                    }
                    ForEach(model.book.timers) { timer in
                        TimerRow(model: model, timer: timer, selected: timer.id == model.selectedTimer?.id)
                    }
                    if !model.finished.isEmpty {
                        Text("Finished")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 12)
                            .padding(.bottom, 2)
                        ForEach(model.finished.reversed(), id: \.id) { info in
                            FinishedRow(model: model, info: info)
                        }
                    }
                }
            }
        }
    }
}

/// A running or paused timer: mini ring, name, remaining time, Pause/Resume, +1 min, Cancel.
private struct TimerRow: View {
    let model: TimePanelModel
    let timer: CountdownTimer
    let selected: Bool

    var body: some View {
        let now = model.now()
        HStack(spacing: 10) {
            SweepLayerView(state: CountdownSweep.ring(for: timer, at: now),
                           style: SweepStyle(arcRadius: 0.82, arcWidth: 3.5, arcOpacity: timer.isPaused ? 0.5 : 1,
                                             showsCap: false))
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(timer.displayName)
                    .lineLimit(1)
                Group {
                    if let left = timer.pausedRemaining {
                        Text("\(DurationFormat.clock(left)) · Paused")
                    } else {
                        Text(timerInterval: now...max(now, timer.end), countsDown: true)
                    }
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                model.togglePause(timer.id)
            } label: {
                Image(systemName: timer.isPaused ? "play.fill" : "pause.fill")
            }
            .help(timer.isPaused ? "Resume" : "Pause")
            .accessibilityLabel(timer.isPaused ? "Resume \(timer.displayName)" : "Pause \(timer.displayName)")
            Button("+1 min") { model.addMinute(timer.id) }
                .accessibilityLabel("Add a minute to \(timer.displayName)")
            Button {
                model.cancel(timer.id)
            } label: {
                Image(systemName: "xmark")
            }
            .help("Cancel")
            .accessibilityLabel("Cancel \(timer.displayName)")
        }
        .buttonStyle(.borderless)
        .frame(height: 44)
        .nativeRow(selected: selected)
        .contentShape(Rectangle())
        .onTapGesture { model.select(timer.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(timer.displayName)
    }
}

/// A timer that ran out: Restart, +1 min, Dismiss.
private struct FinishedRow: View {
    let model: TimePanelModel
    let info: FinishedTimer

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "bell.fill")
                .foregroundStyle(.orange)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(info.name ?? "Timer")
                    .lineLimit(1)
                Text(info.finishedWhileClosed ? "Finished while qalm was not running" : "Finished · \(TimeText.length(info.total))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Restart") { model.restartFinished(info.id) }
            Button("+1 min") { model.extendFinished(info.id) }
            Button {
                model.dismissFinished(info.id)
            } label: {
                Image(systemName: "xmark")
            }
            .help("Dismiss")
            .accessibilityLabel("Dismiss \(info.name ?? "timer")")
        }
        .buttonStyle(.borderless)
        .frame(height: 44)
        .nativeRow(selected: false)
        .accessibilityElement(children: .contain)
    }
}

/// Lays chips out left to right, wrapping onto new lines.
struct ChipFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(subviews, width: width)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let used = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            for (index, x) in zip(row.indices, row.xs) {
                subviews[index].place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + row.y), proposal: .unspecified)
            }
        }
    }

    private struct Row {
        var indices: [Int] = []
        var xs: [CGFloat] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if !row.indices.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row(y: row.y + row.height + spacing)
            }
            let x = row.indices.isEmpty ? 0 : row.width + spacing
            row.indices.append(index)
            row.xs.append(x)
            row.width = x + size.width
            row.height = max(row.height, size.height)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
