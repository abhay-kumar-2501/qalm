import Charts
import QalmCore
import SwiftUI

/// What the focus stats show, computed from a `FocusLedger` (only when the ledger changes).
struct FocusStatsModel: Equatable {
    struct Bar: Equatable, Identifiable {
        var date: Date
        /// Weekday initial: `M`, `T` …
        var label: String
        var minutes: Double
        var isToday: Bool
        /// 0 (six days ago) … 6 (today).
        var index = 0
        var id: Date { date }
        /// Position on the chart's categorical x axis.
        var slot: String { "\(index)" }
    }

    var todaySeconds: Double = 0
    var todayCompleted = 0
    var todayInterrupted = 0
    var streak = 0
    var week: [Bar] = []
    var weekMeanMinutes: Double = 0
    var completed30 = 0
    var interrupted30 = 0

    /// Completed share of the last 30 days' sessions; nil with no sessions.
    var completionRate: Double? {
        let all = completed30 + interrupted30
        return all > 0 ? Double(completed30) / Double(all) : nil
    }

    static func make(ledger: FocusLedger, now: Date, calendar: Calendar, locale: Locale = .current) -> FocusStatsModel {
        var model = FocusStatsModel()
        let today = ledger.day(now, calendar: calendar)
        model.todaySeconds = today.focusSeconds
        model.todayCompleted = today.completed
        model.todayInterrupted = today.interrupted
        model.streak = ledger.streak(now: now, calendar: calendar)
        var symbols = calendar
        symbols.locale = locale
        let initials = symbols.veryShortWeekdaySymbols
        model.week = ledger.lastDays(7, now: now, calendar: calendar).enumerated().map { index, item in
            let weekday = calendar.component(.weekday, from: item.date)
            let label = initials.indices.contains(weekday - 1) ? initials[weekday - 1] : ""
            return Bar(date: item.date, label: label, minutes: item.day.focusSeconds / 60,
                       isToday: calendar.isDate(item.date, inSameDayAs: now), index: index)
        }
        model.weekMeanMinutes = model.week.isEmpty ? 0 : model.week.reduce(0) { $0 + $1.minutes } / Double(model.week.count)
        for item in ledger.lastDays(30, now: now, calendar: calendar) {
            model.completed30 += item.day.completed
            model.interrupted30 += item.day.interrupted
        }
        return model
    }

    /// One sentence for the chart's accessibility element.
    func chartSummary(calendar: Calendar, locale: Locale = .current) -> String {
        let total = week.reduce(0) { $0 + $1.minutes } * 60
        var text = "Focus time, last 7 days, total \(TimeText.spoken(total))"
        if let best = week.max(by: { $0.minutes < $1.minutes }), best.minutes > 0 {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = locale
            formatter.setLocalizedDateFormatFromTemplate("EEEE")
            text += ", best \(formatter.string(from: best.date)) \(TimeText.spoken(best.minutes * 60))"
        }
        return text + "."
    }
}

/// The Focus tab's detail column: today, sessions and streak tiles, the week chart and the
/// 30-day completion gauge.
struct FocusStats: View {
    let model: TimePanelModel

    var body: some View {
        let stats = model.stats
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: NativeMetrics.spacing) {
                tile("Today", value: TimeText.length(stats.todaySeconds), caption: nil)
                tile("Sessions", value: "\(stats.todayCompleted)",
                     caption: stats.todayInterrupted > 0 ? "\(stats.todayInterrupted) cut short" : nil)
                tile("Streak", value: stats.streak == 1 ? "1 day" : "\(stats.streak) days", caption: nil)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Last 7 days")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if stats.weekMeanMinutes > 0 {
                        Label("Mean \(TimeText.length(stats.weekMeanMinutes * 60)) a day", systemImage: "line.horizontal.3")
                            .labelStyle(MeanLabelStyle())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Chart {
                    ForEach(stats.week) { bar in
                        // Categorical x (the bar's position), so the bars never shift a day
                        // against the labels when the chart's calendar differs from the ledger's.
                        BarMark(x: .value("Day", bar.slot), y: .value("Minutes", bar.minutes))
                            .foregroundStyle(Color.accentColor.opacity(bar.isToday ? 1 : 0.55))
                            .cornerRadius(3)
                    }
                    if stats.weekMeanMinutes > 0 {
                        RuleMark(y: .value("Mean", stats.weekMeanMinutes))
                            .foregroundStyle(.secondary)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
                .chartXAxis {
                    AxisMarks(values: stats.week.map(\.slot)) { value in
                        AxisValueLabel {
                            if let slot = value.as(String.self), let bar = stats.week.first(where: { $0.slot == slot }) {
                                Text(bar.label)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                        AxisGridLine()
                        AxisValueLabel()
                    }
                }
                .chartYAxisLabel("min", position: .topLeading)
                .frame(height: 150)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(stats.chartSummary(calendar: model.calendar))
            }
            .nativeCard()
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Completion")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(stats.completionRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "No sessions yet")
                        .font(.body.monospacedDigit())
                }
                Gauge(value: stats.completionRate ?? 0) {
                    Text("Completion")
                }
                .gaugeStyle(.accessoryLinearCapacity)
                .tint(Color.accentColor)
                .labelsHidden()
                Text("Last 30 days: \(stats.completed30) completed, \(stats.interrupted30) cut short")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .nativeCard()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Completion, last 30 days")
            .accessibilityValue(stats.completionRate.map { "\(Int(($0 * 100).rounded())) percent" } ?? "No sessions yet")
        }
    }

    private func tile(_ title: String, value: String, caption: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(caption ?? " ")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .nativeCard()
        .accessibilityElement(children: .combine)
    }
}

/// A short dashed line (matching the mean rule) before the caption.
private struct MeanLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 4))
                path.addLine(to: CGPoint(x: 14, y: 4))
            }
            .stroke(.secondary, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .frame(width: 14, height: 8)
            configuration.title
        }
    }
}
