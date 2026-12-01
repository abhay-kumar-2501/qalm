import QalmCore
import SwiftUI

/// Lap arithmetic for the Stopwatch tab: splits, the fastest and slowest lap, the copy text.
struct LapStats: Equatable {
    struct Row: Equatable, Identifiable {
        /// 1-based lap number.
        var number: Int
        var lapTime: Double
        var total: Double
        var isFastest: Bool
        var isSlowest: Bool
        var id: Int { number }
    }

    /// Cumulative elapsed seconds at each lap, oldest first.
    var laps: [Double]

    /// Fastest and slowest are only marked with at least this many laps.
    static let minimumForMarks = 3

    /// Each lap's own length: the difference from the lap before (the first from zero).
    var splits: [Double] {
        laps.enumerated().map { index, total in total - (index > 0 ? laps[index - 1] : 0) }
    }

    /// Index of the shortest lap (first on a tie), nil under three laps.
    var fastestIndex: Int? {
        guard laps.count >= Self.minimumForMarks else { return nil }
        let s = splits
        return s.indices.min { s[$0] < s[$1] }
    }

    /// Index of the longest lap (first on a tie), nil under three laps.
    var slowestIndex: Int? {
        guard laps.count >= Self.minimumForMarks else { return nil }
        let s = splits
        return s.indices.max { s[$0] < s[$1] || (s[$0] == s[$1] && $0 > $1) }
    }

    /// Completed laps, newest first.
    var rows: [Row] {
        let s = splits
        let fastest = fastestIndex, slowest = slowestIndex
        return laps.indices.reversed().map { index in
            Row(number: index + 1, lapTime: s[index], total: laps[index],
                isFastest: index == fastest, isSlowest: index == slowest && slowest != fastest)
        }
    }

    /// Tab-separated, oldest first, with a header: what "Copy laps" puts on the pasteboard.
    var copyText: String {
        let s = splits
        var lines = ["Lap\tLap time\tTotal"]
        for index in laps.indices {
            lines.append("\(index + 1)\t\(TimeText.hundredths(s[index]))\t\(TimeText.hundredths(laps[index]))")
        }
        return lines.joined(separator: "\n")
    }
}

/// The laps list: the live lap on top, then completed laps newest first.
struct LapList: View {
    let model: TimePanelModel

    var body: some View {
        let stopwatch = model.book.stopwatch
        let stats = LapStats(laps: stopwatch?.laps ?? [])
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Laps")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Copy laps") { model.copyLaps() }
                    .controlSize(.small)
                    .disabled(stats.laps.isEmpty)
            }
            if let stopwatch, !stats.laps.isEmpty {
                header
                ScrollView {
                    VStack(spacing: 0) {
                        liveRow(stopwatch, number: stats.laps.count + 1)
                        ForEach(stats.rows) { row in
                            Divider()
                            lapRow(row)
                        }
                    }
                }
            } else {
                Spacer()
                Text("Press Lap to record a split.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            }
        }
    }

    private var header: some View {
        HStack {
            Text("Lap").frame(width: 56, alignment: .leading)
            Text("Lap time").frame(maxWidth: .infinity, alignment: .trailing)
            Text("Total").frame(maxWidth: .infinity, alignment: .trailing)
            Color.clear.frame(width: 64, height: 1)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func liveRow(_ stopwatch: Stopwatch, number: Int) -> some View {
        HStack {
            Text("Lap \(number)").frame(width: 56, alignment: .leading)
            Group {
                if stopwatch.isPaused {
                    Text(TimeText.hundredths(stopwatch.elapsed(at: model.now()) - (stopwatch.laps.last ?? 0)))
                    Text(TimeText.hundredths(stopwatch.elapsed(at: model.now())))
                } else {
                    Text(.currentDate, format: .stopwatch(startingAt: stopwatch.currentLapStart, showsHours: false,
                                                          maxPrecision: model.stopwatchPrecision))
                    Text(.currentDate, format: .stopwatch(startingAt: stopwatch.started, showsHours: false,
                                                          maxPrecision: model.stopwatchPrecision))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            Color.clear.frame(width: 64, height: 1)
        }
        .font(.body.monospacedDigit())
        .foregroundStyle(Color.accentColor)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Lap \(number), running")
    }

    private func lapRow(_ row: LapStats.Row) -> some View {
        HStack {
            Text("Lap \(row.number)").frame(width: 56, alignment: .leading)
            Text(TimeText.hundredths(row.lapTime)).frame(maxWidth: .infinity, alignment: .trailing)
            Text(TimeText.hundredths(row.total)).frame(maxWidth: .infinity, alignment: .trailing)
            Group {
                if row.isFastest {
                    TagLabel("Fastest", tint: .normal)
                } else if row.isSlowest {
                    TagLabel("Slowest", tint: .warning)
                } else {
                    Color.clear
                }
            }
            .frame(width: 64, alignment: .trailing)
        }
        .font(.body.monospacedDigit())
        .padding(.horizontal, 10)
        .frame(height: 30)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lap \(row.number), \(TimeText.hundredths(row.lapTime)), total \(TimeText.hundredths(row.total))"
                            + (row.isFastest ? ", fastest" : row.isSlowest ? ", slowest" : ""))
    }
}
